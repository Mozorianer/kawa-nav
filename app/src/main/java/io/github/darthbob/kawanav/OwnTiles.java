package io.github.darthbob.kawanav;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.DashPathEffect;
import android.graphics.Paint;
import android.graphics.Path;
import android.util.LruCache;

import java.util.Collections;
import java.util.Comparator;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.LinkedBlockingDeque;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/**
 * KawaNav's own map as tiles, drawn on the phone from the downloaded regions ({@link MapPainter}): no
 * network, nothing sent. The names are not part of the tiles, so they stay upright when the map turns.
 */
final class OwnTiles implements TileSource {

    private final boolean night;
    private final int px;
    private final MapTiles.Listener listener;
    private final LruCache<String, Bitmap> memory;
    private final ThreadPoolExecutor pool;
    private final Set<String> pending = Collections.synchronizedSet(new HashSet<>());
    private volatile Set<String> wanted = Collections.emptySet();
    private volatile MapPainter painter;
    private volatile boolean closed;

    /** @param px how many pixels a tile is wide */
    OwnTiles(Context c, MapTiles.Listener listener, int px) {
        this.night = Ui.night(c);
        this.px = px;
        this.listener = listener;
        int kb = (int) Math.min(64 * 1024, Runtime.getRuntime().maxMemory() / 1024 / 6);
        memory = new LruCache<>(kb) {
            @Override
            protected int sizeOf(String key, Bitmap b) {
                return b.getAllocationByteCount() / 1024;
            }
        };
        // two at a time, the newest request first, as MapTiles does
        pool = new ThreadPoolExecutor(2, 2, 30, TimeUnit.SECONDS, new LinkedBlockingDeque<Runnable>() {
            @Override
            public boolean offer(Runnable r) {
                return offerFirst(r);
            }
        }, r -> {
            Thread t = new Thread(r, "own-map");
            t.setDaemon(true);
            return t;
        });
        pool.allowCoreThreadTimeOut(true);
        Context app = c.getApplicationContext();
        pool.execute(() -> {
            try {
                painter = RoutingData.map(app);
            } catch (Exception e) {
                Logger.log("Own map: unreadable: " + e);
            }
            if (!closed) listener.tileReady();
        });
    }

    /** The downloaded regions show the land at this Web Mercator place; false until they are opened. */
    boolean covers(double x, double y) {
        MapPainter p = painter;
        return p != null && p.covers(lat(y), x * 360 - 180);
    }

    private static double lat(double y) {
        return Math.toDegrees(Math.atan(Math.sinh(Math.PI * (1 - 2 * y))));
    }

    @Override
    public Bitmap get(int z, int x, int y) {
        String key = MapTiles.key(z, x, y);
        Bitmap b = memory.get(key);
        if (b == null && !closed && pending.add(key)) pool.execute(() -> make(key, z, x, y));
        return b;
    }

    @Override
    public Bitmap peek(int z, int x, int y) {
        return memory.get(MapTiles.key(z, x, y));
    }

    @Override
    public void frame(Set<String> keys) {
        wanted = keys;
    }

    @Override
    public void close() {
        closed = true;
        pool.shutdownNow();
        memory.evictAll();
    }

    private void make(String key, int z, int x, int y) {
        try {
            MapPainter p = painter;
            if (closed || p == null || !wanted.contains(key)) return;
            Bitmap b = Bitmap.createBitmap(px, px, Bitmap.Config.ARGB_8888);
            Canvas canvas = new Canvas(b);
            canvas.drawColor(MapPainter.ground(night));
            canvas.scale(px / 256f, px / 256f);
            Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
            paint.setStrokeCap(Paint.Cap.ROUND);
            paint.setStrokeJoin(Paint.Join.ROUND);
            Path path = new Path();
            for (MapPainter.Item i : p.tile(z, x, y, night)) {
                path.rewind();
                path.setFillType(Path.FillType.EVEN_ODD); // an island is a hole in its lake
                for (float[] l : i.lines) {
                    path.moveTo(l[0], l[1]);
                    for (int k = 2; k < l.length; k += 2) path.lineTo(l[k], l[k + 1]);
                    if (i.fill) path.close();
                }
                paint.setStyle(i.fill ? Paint.Style.FILL : Paint.Style.STROKE);
                paint.setColor(i.colour);
                paint.setStrokeWidth(i.width);
                paint.setStrokeCap(i.dash == null ? Paint.Cap.ROUND : Paint.Cap.BUTT);
                paint.setPathEffect(i.dash == null ? null : new DashPathEffect(i.dash, 0));
                canvas.drawPath(path, paint);
            }
            if (closed) return;
            memory.put(key, b);
            listener.tileReady();
        } catch (RuntimeException e) {
            Logger.log("Own map: tile " + key + ": " + e);
        } finally {
            pending.remove(key);
        }
    }

    // ------------------------------------------------------------------ names

    private volatile List<MapPlace> names = Collections.emptyList();
    /** The squares {@link #names} are of. */
    private volatile List<MapSearch.Block> named = List.of();
    private volatile boolean naming;
    /** Squares seen lately; only used by the one that is {@link #naming}. */
    private final LruCache<MapSearch.Block, List<MapPlace>> known = new LruCache<>(200);

    /**
     * The names of an area (Web Mercator), the most important first. Those of the last look until new ones
     * are found, which is announced like a tile.
     */
    List<MapPlace> names(double x0, double y0, double x1, double y1, double zoom, boolean turned) {
        MapPainter p = painter;
        if (p == null || closed) return names;
        List<MapSearch.Block> of = MapSearch.blocks(new MapSheet.Bounds(lat(y1), x0 * 360 - 180, lat(y0), x1 * 360 - 180), zoom, turned);
        if (!naming && !of.equals(named)) {
            naming = true;
            pool.execute(() -> {
                List<MapPlace> l = new ArrayList<>();
                try {
                    for (MapSearch.Block k : of) {
                        List<MapPlace> found = known.get(k);
                        if (found == null) known.put(k, found = MapSearch.labels(k, p.sheets));
                        l.addAll(found);
                    }
                } catch (RuntimeException e) {
                    Logger.log("Own map: names: " + e);
                }
                // those of the more important kinds first, whichever square they are of
                l.sort(Comparator.comparingInt(q -> q.kind));
                names = l;
                named = of;
                naming = false;
                if (!closed) listener.tileReady();
            });
        }
        return names;
    }
}
