package io.github.darthbob.kawanav;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * KawaNav's own map: what a tile shows, in which colours. Black and green like the dash, made for
 * riding: winding roads are green, unpaved ones dashed, and little else is there to look at. It only
 * says what to draw; {@link OwnTiles} fills and strokes it. The same look as the iPhone app's
 * (MapPainter.swift). Plain Java; safe to use from several threads.
 */
final class MapPainter {

    /** Lines of one look, in points of the tile (0..256, y down): {x, y, x, y…} each. */
    static final class Item {
        final List<float[]> lines;
        /** Filled, else stroked with {@link #width}. */
        final boolean fill;
        final int colour;
        final float width;
        /** {on, off}, null: a plain line. */
        final float[] dash;

        Item(List<float[]> lines, boolean fill, int colour, float width, float[] dash) {
            this.lines = lines;
            this.fill = fill;
            this.colour = colour;
            this.width = width;
            this.dash = dash;
        }
    }

    // the colours of a look, dark and light
    private static final int GROUND = 0, BUILT_UP = 1, WOOD = 2, WATER = 3, ICE = 4, RIVER = 5, RAIL = 6, EDGE = 7,
            SMALL = 8, TERTIARY = 9, SECONDARY = 10, PRIMARY = 11, MOTORWAY = 12, WINDING = 13, UNPAVED = 14;
    private static final int[] DARK = {0xFF0A0C0B, 0xFF1F2322, 0xFF11281A, 0xFF10303B, 0xFF26343A, 0xFF164453, 0xFF3C4340,
            0xFF050606, 0xFF454C48, 0xFF69736D, 0xFF8A958E, 0xFFAEB9B2, 0xFFE2E9E4, 0xFF3F9A1F, 0xFFA9743A};
    private static final int[] LIGHT = {0xFFF3F5F1, 0xFFE3E6E1, 0xFFCFE4CA, 0xFFA6D2E4, 0xFFE4F2F7, 0xFF8CC3DA, 0xFFB4BAB6,
            0xFFAEB6B0, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFF7F9D9, 0xFFF6E9B0, 0xFF5B6660, 0xFF58B52B, 0xFFB07A3C};

    private final RouteGraph graph;
    final List<MapSheet> sheets;

    MapPainter(RouteGraph graph, List<MapSheet> sheets) {
        this.graph = graph;
        this.sheets = Collections.unmodifiableList(new ArrayList<>(sheets));
    }

    static int ground(boolean dark) {
        return (dark ? DARK : LIGHT)[GROUND];
    }

    /** The maps show the land around this place. */
    boolean covers(double lat, double lon) {
        for (MapSheet s : sheets) if (s.covers(lat, lon)) return true;
        return false;
    }

    /** The area of a tile, with a margin for what is drawn over its edge. */
    private static MapSheet.Bounds bounds(int z, int x, int y) {
        double n = Math.pow(2, z), m = 0.06;
        return new MapSheet.Bounds(lat((y + 1 + m) / n), (x - m) / n * 360 - 180, lat((y - m) / n), (x + 1 + m) / n * 360 - 180);
    }

    private static double lat(double y) {
        return Math.toDegrees(Math.atan(Math.sinh(Math.PI * (1 - 2 * y))));
    }

    /** What the tile shows, the lowest first. */
    List<Item> tile(int z, int x, int y, boolean dark) {
        int[] look = dark ? DARK : LIGHT;
        MapSheet.Bounds b = bounds(z, x, y);
        double scale = 256 * Math.pow(2, z);
        List<List<float[]>> woods = new ArrayList<>(), towns = new ArrayList<>(), ice = new ArrayList<>(), water = new ArrayList<>();
        Map<Integer, List<float[]>> thin = new TreeMap<>(), roads = new TreeMap<>();
        int level = z >= 12 ? MapSheet.NEAR : z >= 9 ? MapSheet.MIDDLE : MapSheet.FAR;
        for (MapSheet s : sheets) {
            s.eachShape(level, b, (kind, lines) -> {
                if (kind >= MapSheet.ROAD && z >= 12 || kind == MapSheet.STREAM && z < 13 || kind == MapSheet.RAIL && z < 11) return;
                List<float[]> drawn = new ArrayList<>(lines.size());
                for (int[] l : lines) {
                    float[] p = new float[l.length];
                    for (int i = 0; i < l.length; i += 2) {
                        p[i] = (float) (MapTiles.x(l[i + 1] / 1e5) * scale - x * 256.0);
                        p[i + 1] = (float) (MapTiles.y(l[i] / 1e5) * scale - y * 256.0);
                    }
                    drawn.add(p);
                }
                switch (kind) {
                    case MapSheet.BUILT_UP: towns.add(drawn); break;
                    case MapSheet.WOOD: woods.add(drawn); break;
                    case MapSheet.ICE: ice.add(drawn); break;
                    case MapSheet.WATER: water.add(drawn); break;
                    default: (kind >= MapSheet.ROAD ? roads : thin).computeIfAbsent(kind, k -> new ArrayList<>()).addAll(drawn); break;
                }
            });
        }
        if (z >= 12 && graph != null) near(b, z, scale, x * 256.0, y * 256.0, roads);

        List<Item> out = new ArrayList<>();
        for (List<float[]> a : woods) out.add(new Item(a, true, look[WOOD], 0, null));
        for (List<float[]> a : towns) out.add(new Item(a, true, look[BUILT_UP], 0, null));
        for (List<float[]> a : ice) out.add(new Item(a, true, look[ICE], 0, null));
        for (List<float[]> a : water) out.add(new Item(a, true, look[WATER], 0, null));
        for (Map.Entry<Integer, List<float[]>> e : thin.entrySet()) {
            boolean rail = e.getKey() == MapSheet.RAIL;
            float w = rail ? z < 14 ? 1 : 1.6f : e.getKey() == MapSheet.STREAM ? 0.8f
                    : (float) Math.min(5, Math.max(0.8, Math.pow(1.35, z - 11)));
            out.add(new Item(e.getValue(), false, look[rail ? RAIL : RIVER], w, rail ? new float[]{5, 2.5f} : null));
        }

        // the small roads first, all their edges below all their fillings
        List<Integer> order = new ArrayList<>(roads.keySet());
        order.sort((p, q) -> Integer.compare(rank(p), rank(q)));
        if (z >= 11) {
            for (int k : order) out.add(new Item(roads.get(k), false, look[EDGE], width(k, z) + (z >= 14 ? 2 : 1.4f), null));
        }
        for (int k : order) {
            int cls = k & 31;
            boolean rough = (k & MapSheet.UNPAVED) != 0, winding = (k & MapSheet.WINDING) != 0;
            int colour = cls <= 3 ? MOTORWAY : rough ? UNPAVED : winding ? WINDING : cls <= 5 ? PRIMARY : cls <= 7 ? SECONDARY
                    : cls <= 9 ? TERTIARY : SMALL;
            float w = width(k, z);
            out.add(new Item(roads.get(k), false, look[colour], w,
                    rough && z >= 11 ? new float[]{Math.max(3, w * 1.6f), Math.max(2, w)} : null));
        }
        return out;
    }

    private static int rank(int kind) {
        return (20 - (kind & 31)) * 4 + ((kind & MapSheet.WINDING) != 0 ? 1 : 0);
    }

    private static float width(int kind, int z) {
        int cls = kind & 31;
        double base;
        switch (cls) {
            case 0: case 2: base = 5.5; break;
            case 4: base = 5; break;
            case 6: base = 4.4; break;
            case 8: base = 3.6; break;
            case 1: case 3: case 5: case 7: case 9: base = 3; break;
            case 10: base = 2.8; break;
            default: base = 2.2; break;
        }
        double winding = (kind & MapSheet.WINDING) != 0 ? 1.15 : 1;
        return (float) Math.max(cls <= 4 ? 1.1 : 0.7, base * winding * Math.pow(1.32, z - 14));
    }

    /** The roads themselves, from the graph. */
    private void near(MapSheet.Bounds b, int z, double scale, double left, double top, Map<Integer, List<float[]>> roads) {
        int most = z >= 13 ? 13 : 10;
        graph.eachEdge(b.south, b.west, b.north, b.east, e -> {
            int f = graph.flags(e), cls = RouteGraph.roadClass(f);
            if (cls > most) return;
            int[] p = graph.points(e);
            float[] line = new float[p.length];
            int n = 0;
            for (int i = 0; i < p.length; i += 2) {
                float px = (float) (MapTiles.x(p[i + 1] / 1e7) * scale - left), py = (float) (MapTiles.y(p[i] / 1e7) * scale - top);
                // points closer than can be seen are passed over
                if (n > 0 && Math.abs(line[n - 2] - px) + Math.abs(line[n - 1] - py) < 0.4f) continue;
                line[n++] = px;
                line[n++] = py;
            }
            if (n == 2) {
                line[n++] = line[0] + 0.3f;
                line[n++] = line[1];
            }
            int kind = MapSheet.ROAD | cls;
            if (RouteGraph.surface(f) >= 2) kind |= MapSheet.UNPAVED;
            if (RouteGraph.curvy(f) >= 2 && cls > 1 && (f & RouteGraph.F_URBAN) == 0) kind |= MapSheet.WINDING;
            roads.computeIfAbsent(kind, k -> new ArrayList<>()).add(n == line.length ? line : java.util.Arrays.copyOf(line, n));
        });
    }
}
