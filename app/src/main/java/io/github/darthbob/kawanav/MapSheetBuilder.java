package io.github.darthbob.kawanav;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;

/**
 * Collects what a region's map shows besides its roads, and its places, and writes the {@link MapSheet}.
 * {@link PbfImporter} hands it the shapes and places of the extract, then the finished routing graph gives
 * the streets and the roads as seen from far away. The shapes wait in temporary files, so a big region
 * stays out of the memory. A line is {lat7, lon7, lat7, lon7…}. Plain Java, like the importer.
 */
final class MapSheetBuilder {

    private static final class Entry {
        final int kind, lat, lon;
        final String name;
        String detail;

        Entry(int kind, String name, String detail, int lat, int lon) {
            this.kind = kind;
            this.name = name;
            this.detail = detail;
            this.lat = lat;
            this.lon = lon;
        }
    }

    interface Check {
        void run() throws Exception;
    }

    private final File dir;
    private final Layer[] layers = new Layer[3];
    private List<Entry> places = new ArrayList<>();

    /** The temporary files go to {@code dir}. */
    MapSheetBuilder(File dir) throws IOException {
        this.dir = dir;
        for (int l = 0; l < 3; l++) layers[l] = new Layer(l);
    }

    /** Also from several threads. */
    synchronized void place(int kind, String name, String detail, int lat7, int lon7) {
        places.add(new Entry(kind, name, detail, lat7, lon7));
    }

    /** The shapes of one level, in temporary files. */
    private final class Layer {
        final int level;
        final File bytesFile, fromFile, pairsFile;
        private final DataOutputStream bytes, from, pairs;
        int shapes, pairCount, size;

        Layer(int level) throws IOException {
            this.level = level;
            bytesFile = new File(dir, "sheet-shapes" + level);
            fromFile = new File(dir, "sheet-from" + level);
            pairsFile = new File(dir, "sheet-cells" + level);
            bytes = out(bytesFile);
            from = out(fromFile);
            pairs = out(pairsFile);
        }

        void add(int kind, List<int[]> lines) throws IOException {
            from.writeInt(size);
            number(kind);
            int la = 0, lo = 0, south = Integer.MAX_VALUE, west = south, north = Integer.MIN_VALUE, east = north;
            for (int[] line : lines) {
                number(line.length / 2);
                for (int i = 0; i < line.length; i += 2) {
                    int a = (int) Math.round(line[i] / 100.0), b = (int) Math.round(line[i + 1] / 100.0);
                    signed(a - la);
                    signed(b - lo);
                    la = a;
                    lo = b;
                    south = Math.min(south, line[i]);
                    north = Math.max(north, line[i]);
                    west = Math.min(west, line[i + 1]);
                    east = Math.max(east, line[i + 1]);
                }
            }
            double cell = MapSheet.CELL[level];
            for (int r = MapSheet.row(south / 1e7, cell); r <= MapSheet.row(north / 1e7, cell); r++) {
                for (int c = MapSheet.column(west / 1e7, cell); c <= MapSheet.column(east / 1e7, cell); c++) {
                    pairs.writeLong((long) MapSheet.id(r, c) << 32 | shapes);
                    pairCount++;
                }
            }
            shapes++;
        }

        private void number(int v) throws IOException {
            while ((v & ~0x7F) != 0) {
                bytes.write(v & 0x7F | 0x80);
                size++;
                v >>>= 7;
            }
            bytes.write(v);
            size++;
        }

        private void signed(int v) throws IOException {
            number(v << 1 ^ v >> 31);
        }

        void close() throws IOException {
            from.writeInt(size);
            bytes.close();
            from.close();
            pairs.close();
        }
    }

    private static DataOutputStream out(File f) throws IOException {
        return new DataOutputStream(new PbfImporter.PlainBufferedOut(new FileOutputStream(f), 1 << 16));
    }

    private static DataInputStream in(File f) throws IOException {
        return new DataInputStream(new PbfImporter.PlainBufferedIn(new FileInputStream(f), 1 << 16));
    }

    /** Lets go of the places while the importer needs the memory; {@link #finish} reads them again. */
    void rest() throws IOException {
        try (DataOutputStream o = out(new File(dir, "sheet-places"))) {
            o.writeInt(places.size());
            for (Entry e : places) {
                o.writeByte(e.kind);
                o.writeUTF(e.name);
                o.writeUTF(e.detail);
                o.writeInt(e.lat);
                o.writeInt(e.lon);
            }
        }
        places = new ArrayList<>();
    }

    /** Closes the temporary files of a conversion that did not come to its end. */
    void abandon() {
        for (Layer l : layers) {
            try {
                l.close();
            } catch (IOException e) {
                // they are deleted next
            }
        }
    }

    // ------------------------------------------------------------------ shapes

    /** A shape as exact as each distance needs it; what is too small to be seen is left out. */
    void shape(int kind, List<int[]> lines) throws IOException {
        for (int l = 0; l < 3; l++) {
            if (kind == MapSheet.STREAM && l != MapSheet.NEAR || kind == MapSheet.RAIL && l == MapSheet.FAR) return;
            if (!MapSheet.isArea(kind)) {
                for (int[] line : lines) line(kind, line, l);
                continue;
            }
            List<int[]> kept = new ArrayList<>(lines.size());
            boolean seen = false;
            for (int[] line : lines) {
                int[] s = simple(line, MapSheet.TOLERANCE[l]);
                double area = area(s);
                if (s.length <= 6 || area < MapSheet.SMALLEST[l] / 4) continue;
                kept.add(s);
                seen |= area >= MapSheet.SMALLEST[l];
            }
            if (!seen) return;
            layers[l].add(kind, kept);
            lines = kept;
        }
    }

    /** Long lines in pieces: each is found where it is. */
    private void line(int kind, int[] line, int level) throws IOException {
        int[] s = simple(line, MapSheet.TOLERANCE[level]);
        int n = s.length / 2;
        for (int i = 0; i < n - 1; ) {
            int end = Math.min(n - 1, i + 40);
            layers[level].add(kind, List.of(Arrays.copyOfRange(s, i * 2, end * 2 + 2)));
            i = end;
        }
    }

    private static final double KY = 0.0111195; // metres in 1e-7 degrees

    private static double kx(int lat7) {
        return KY * Math.max(0.05, Math.cos(Math.toRadians(lat7 / 1e7)));
    }

    /** Douglas and Peucker: without the points that are less than so many metres off the line. */
    static int[] simple(int[] line, double metres) {
        int n = line.length / 2;
        if (n <= 2) return line;
        double kx = kx(line[0]);
        boolean[] keep = new boolean[n];
        keep[0] = keep[n - 1] = true;
        int kept = 2, top = 0;
        int[] stack = new int[64];
        stack[top++] = 0;
        stack[top++] = n - 1;
        while (top > 0) {
            int b = stack[--top], a = stack[--top];
            if (b - a <= 1) continue;
            double ax = line[2 * a + 1], ay = line[2 * a];
            double dx = (line[2 * b + 1] - ax) * kx, dy = (line[2 * b] - ay) * KY, len2 = dx * dx + dy * dy;
            double worst = 0;
            int at = a;
            for (int i = a + 1; i < b; i++) {
                double x = (line[2 * i + 1] - ax) * kx, y = (line[2 * i] - ay) * KY;
                double t = len2 < 1e-9 ? 0 : Math.max(0, Math.min(1, (x * dx + y * dy) / len2));
                double d = (x - t * dx) * (x - t * dx) + (y - t * dy) * (y - t * dy);
                if (d > worst) {
                    worst = d;
                    at = i;
                }
            }
            if (worst <= metres * metres) continue;
            keep[at] = true;
            kept++;
            if (top + 4 > stack.length) stack = Arrays.copyOf(stack, stack.length * 2);
            stack[top++] = a;
            stack[top++] = at;
            stack[top++] = at;
            stack[top++] = b;
        }
        if (kept == n) return line;
        int[] out = new int[kept * 2];
        for (int i = 0, k = 0; i < n; i++) {
            if (!keep[i]) continue;
            out[k++] = line[2 * i];
            out[k++] = line[2 * i + 1];
        }
        return out;
    }

    /** Square metres of a ring. */
    static double area(int[] ring) {
        if (ring.length == 0) return 0;
        double kx = kx(ring[0]), sum = 0, lx = 0, ly = 0;
        for (int i = 0; i < ring.length; i += 2) {
            double x = ((double) ring[i + 1] - ring[1]) * kx, y = ((double) ring[i] - ring[0]) * KY;
            sum += lx * y - x * ly;
            lx = x;
            ly = y;
        }
        return Math.abs(sum) / 2;
    }

    private static long first(int[] line) {
        return (long) line[0] << 32 | line[1] & 0xFFFFFFFFL;
    }

    private static long last(int[] line) {
        return (long) line[line.length - 2] << 32 | line[line.length - 1] & 0xFFFFFFFFL;
    }

    /** {@code b} put to the end of {@code a}, the point they share once. */
    private static int[] join(int[] a, int[] b) {
        int[] r = Arrays.copyOf(a, a.length + b.length - 2);
        System.arraycopy(b, 2, r, a.length, b.length - 2);
        return r;
    }

    private static int[] reversed(int[] a) {
        int[] r = new int[a.length];
        for (int i = 0; i < a.length; i += 2) {
            r[i] = a[a.length - 2 - i];
            r[i + 1] = a[a.length - 1 - i];
        }
        return r;
    }

    /**
     * Ways put together to closed rings. One that stays open (it goes on beyond the extract) is left out,
     * or closed straight.
     */
    static List<int[]> rings(List<int[]> ways, boolean closing) {
        List<int[]> out = new ArrayList<>(), open = new ArrayList<>();
        Map<Long, List<Integer>> ends = new HashMap<>();
        for (int[] w : ways) {
            if (w.length < 4) continue;
            if (first(w) == last(w)) {
                out.add(w);
                continue;
            }
            ends.computeIfAbsent(first(w), k -> new ArrayList<>(2)).add(open.size());
            ends.computeIfAbsent(last(w), k -> new ArrayList<>(2)).add(open.size());
            open.add(w);
        }
        boolean[] used = new boolean[open.size()];
        for (int i = 0; i < used.length; i++) {
            if (used[i]) continue;
            used[i] = true;
            int[] ring = open.get(i);
            while (first(ring) != last(ring)) {
                int next = -1;
                for (int k : ends.get(last(ring))) {
                    if (!used[k]) {
                        next = k;
                        break;
                    }
                }
                if (next < 0) break;
                used[next] = true;
                int[] on = open.get(next);
                ring = join(ring, first(on) == last(ring) ? on : reversed(on));
            }
            if (first(ring) == last(ring)) out.add(ring);
            else if (closing && ring.length > 6) out.add(join(ring, new int[]{0, 0, ring[0], ring[1]}));
        }
        return out;
    }

    // ------------------------------------------------------------------ roads

    private static final class Best {
        double length = -1;
        int lat, lon;
        String name, town;

        void take(double length, int lat, int lon) {
            this.length = length;
            this.lat = lat;
            this.lon = lon;
        }
    }

    /** The streets as places, the roads for the view from afar and their numbers. */
    private void roads(RouteGraph graph, Check check) throws Exception {
        nameTowns();
        Towns towns = new Towns(places);
        Map<String, Best> streets = new HashMap<>(), numbers = new HashMap<>();
        for (int e = 0; e < graph.edgeCount(); e++) {
            if (e % 50_000 == 0) check.run();
            String name = graph.name(e), ref = graph.ref(e);
            if (name.isEmpty() && ref.isEmpty()) continue;
            double length = graph.length(e);
            int cls = RouteGraph.roadClass(graph.flags(e));
            int[] p = graph.points(e);
            int m = p.length / 4 * 2, lat = p[m], lon = p[m + 1];
            if (!name.isEmpty() && cls > 1) {
                String town = towns.of(lat, lon);
                Best b = streets.computeIfAbsent(name + "\n" + town, k -> new Best());
                b.name = name;
                b.town = town;
                if (length > b.length) b.take(length, lat, lon);
            }
            // one sign for a number in so many kilometres
            if (!ref.isEmpty() && cls <= 7 && !RouteGraph.isLink(cls)) {
                String one = ref.split(";")[0].trim();
                if (one.isEmpty() || one.length() > 8) continue;
                Best b = numbers.computeIfAbsent(one + " " + lat / 1_000_000 + " " + lon / 1_500_000, k -> new Best());
                b.name = one;
                if (length > b.length) b.take(length, lat, lon);
            }
        }
        for (Best b : streets.values()) place(MapPlace.STREET, b.name, b.town, b.lat, b.lon);
        for (Best b : numbers.values()) place(MapPlace.ROAD_NUMBER, b.name, "", b.lat, b.lon);
        for (Entry p : places) {
            if (!MapPlace.settlement(p.kind) && p.detail.isEmpty() && p.kind != MapPlace.ROAD_NUMBER) {
                p.detail = towns.of(p.lat, p.lon);
            }
        }
        chains(graph, MapSheet.MIDDLE, 9, check);
        chains(graph, MapSheet.FAR, 5, check);
    }

    /** A hamlet or part of a town says which town it belongs to. */
    private void nameTowns() {
        List<Entry> big = new ArrayList<>();
        for (Entry p : places) if (p.kind == MapPlace.CITY || p.kind == MapPlace.TOWN) big.add(p);
        Towns towns = new Towns(big);
        for (Entry p : places) {
            if (p.kind != MapPlace.HAMLET && p.kind != MapPlace.SUBURB && p.kind != MapPlace.VILLAGE) continue;
            String town = towns.of(p.lat, p.lon);
            if (!town.equals(p.name)) p.detail = town;
        }
    }

    private static int kind(RouteGraph g, int e) {
        int f = g.flags(e), cls = RouteGraph.roadClass(f);
        return MapSheet.ROAD | cls | (RouteGraph.curvy(f) >= 2 && cls > 1 ? MapSheet.WINDING : 0)
                | (RouteGraph.surface(f) >= 2 ? MapSheet.UNPAVED : 0);
    }

    /** Degrees between two directions, 0 to 180. */
    private static int turn(int from, int to) {
        int d = Math.abs(to - from) % 360;
        return d > 180 ? 360 - d : d;
    }

    /** The roads up to a class, joined to long lines where they go on alike: those can be made simple. */
    private void chains(RouteGraph g, int level, int most, Check check) throws Exception {
        boolean[] used = new boolean[g.edgeCount()];
        int[] out = new int[g.degreeBound()];
        for (int e = 0; e < used.length; e++) {
            if (e % 50_000 == 0) check.run();
            int cls = RouteGraph.roadClass(g.flags(e));
            if (used[e] || cls > most || level == MapSheet.FAR && RouteGraph.isLink(cls)) continue;
            used[e] = true;
            int kind = kind(g, e);
            int[] behind = onward(g, e * 2 + 1, kind, used, out), ahead = onward(g, e * 2, kind, used, out);
            int[] line = g.points(e);
            if (behind != null) line = join(reversed(behind), line);
            if (ahead != null) line = join(line, ahead);
            line(kind, line, level);
        }
    }

    /** The line that goes on from the end of a road the way it is ridden, null when none does. */
    private static int[] onward(RouteGraph g, int state, int kind, boolean[] used, int[] out) {
        List<int[]> parts = new ArrayList<>();
        int size = 2;
        for (int step = 0; step < 400; step++) {
            int n = g.out(g.to(state), out), next = -1, best = 60, from = g.endBearing(state);
            for (int i = 0; i < n; i++) {
                int e = RouteGraph.edgeOf(out[i]);
                int turn = turn(from, g.startBearing(out[i]));
                if (used[e] || turn >= best || kind(g, e) != kind) continue;
                best = turn;
                next = out[i];
            }
            if (next < 0) break;
            used[RouteGraph.edgeOf(next)] = true;
            int[] p = g.points(RouteGraph.edgeOf(next), RouteGraph.reversed(next));
            parts.add(p);
            size += p.length - 2;
            state = next;
        }
        if (parts.isEmpty()) return null;
        int[] line = new int[size];
        line[0] = parts.get(0)[0];
        line[1] = parts.get(0)[1];
        int at = 2;
        for (int[] p : parts) {
            System.arraycopy(p, 2, line, at, p.length - 2);
            at += p.length - 2;
        }
        return line;
    }

    /** Finds the town a place belongs to: near, and a city reaches further than a village. */
    private static final class Towns {
        private final Map<Long, List<Entry>> cells = new HashMap<>();
        private final Map<Long, String> known = new HashMap<>();

        Towns(List<Entry> places) {
            for (Entry p : places) {
                if (p.kind <= MapPlace.VILLAGE) cells.computeIfAbsent(cell(p.lat, p.lon, 1_000_000), k -> new ArrayList<>()).add(p);
            }
        }

        private static long cell(int lat, int lon, int size) {
            return Math.floorDiv(lat, size) * 10_000_000L + Math.floorDiv(lon, size);
        }

        String of(int lat, int lon) {
            return known.computeIfAbsent(cell(lat, lon, 30_000), k -> {
                long home = cell(lat, lon, 1_000_000);
                double best = Double.MAX_VALUE;
                String name = "";
                for (int dy = -2; dy <= 2; dy++) {
                    for (int dx = -2; dx <= 2; dx++) {
                        for (Entry t : cells.getOrDefault(home + dy * 10_000_000L + dx, List.of())) {
                            double reach = t.kind == MapPlace.CITY ? 5 : t.kind == MapPlace.TOWN ? 2.2 : 1;
                            double d = Ride.distanceM(lat / 1e7, lon / 1e7, t.lat / 1e7, t.lon / 1e7) / reach;
                            if (d < best) {
                                best = d;
                                name = t.name;
                            }
                        }
                    }
                }
                return name;
            });
        }
    }

    // ------------------------------------------------------------------ writing

    /** Little-endian numbers into a file, every part of it a multiple of four bytes long. */
    private static final class Out implements AutoCloseable {
        private final OutputStream o;
        private int odd;

        Out(File f) throws IOException {
            o = new PbfImporter.PlainBufferedOut(new FileOutputStream(f), 1 << 16);
        }

        void i(int v) throws IOException {
            o.write(v);
            o.write(v >> 8);
            o.write(v >> 16);
            o.write(v >> 24);
        }

        void bytes(byte[] b, int n) throws IOException {
            o.write(b, 0, n);
            odd = (odd + n) % 4;
        }

        void pad() throws IOException {
            for (; odd % 4 != 0; odd++) o.write(0);
            odd = 0;
        }

        @Override
        public void close() throws IOException {
            o.close();
        }
    }

    private static final class Ints {
        int[] a = new int[4];
        int size;

        void add(int v) {
            if (size == a.length) a = Arrays.copyOf(a, size * 2);
            a[size++] = v;
        }
    }

    /** Adds the roads of the region's finished graph and writes the sheet into its folder. */
    void finish(File routingDir, Check check) throws Exception {
        try (DataInputStream p = in(new File(dir, "sheet-places"))) {
            for (int n = p.readInt(); n > 0; n--) {
                int kind = p.readByte();
                place(kind, p.readUTF(), p.readUTF(), p.readInt(), p.readInt());
            }
        }
        RouteGraph graph = RouteGraph.open(List.of(routingDir));
        try {
            roads(graph, check);
        } finally {
            graph.close();
        }
        for (Layer l : layers) l.close();
        check.run();

        File fresh = new File(routingDir, MapSheet.FILE + ".new");
        try {
            int[] counts = new int[19];
            try (Out o = new Out(fresh)) {
                for (int i = 0; i < MapSheet.HEADER_INTS; i++) o.i(0);
                for (Layer l : layers) {
                    write(l, o, counts);
                    check.run();
                }
                writePlaces(o, counts);
            }
            java.nio.ByteBuffer head = java.nio.ByteBuffer.allocate(8 + 4 * counts.length).order(java.nio.ByteOrder.LITTLE_ENDIAN);
            head.putInt(MapSheet.MAGIC).putInt(MapSheet.FORMAT);
            for (int c : counts) head.putInt(c);
            try (RandomAccessFile f = new RandomAccessFile(fresh, "rw")) {
                f.write(head.array());
                f.getFD().sync();
            }
            if (!fresh.renameTo(new File(routingDir, MapSheet.FILE))) throw new IOException("cannot store the map");
        } finally {
            fresh.delete();
        }
    }

    private static void write(Layer l, Out o, int[] counts) throws IOException {
        try (DataInputStream from = in(l.fromFile)) {
            for (int i = 0; i <= l.shapes; i++) o.i(from.readInt());
        }
        long[] pairs = new long[l.pairCount];
        try (DataInputStream p = in(l.pairsFile)) {
            for (int i = 0; i < pairs.length; i++) pairs[i] = p.readLong();
        }
        Arrays.sort(pairs);
        int cells = 0;
        for (int i = 0; i < pairs.length; i++) {
            if (i > 0 && pairs[i] >> 32 == pairs[i - 1] >> 32) continue;
            o.i((int) (pairs[i] >> 32));
            o.i(i);
            cells++;
        }
        o.i(Integer.MAX_VALUE);
        o.i(pairs.length);
        for (long p : pairs) o.i((int) p);
        try (FileInputStream b = new FileInputStream(l.bytesFile)) {
            byte[] buf = new byte[1 << 16];
            for (int n; (n = b.read(buf)) > 0; ) o.bytes(buf, n);
        }
        o.pad();
        counts[l.level * 4] = l.shapes;
        counts[l.level * 4 + 1] = cells;
        counts[l.level * 4 + 2] = pairs.length;
        counts[l.level * 4 + 3] = l.size;
    }

    private static int cell(Entry p) {
        return MapSheet.id(MapSheet.row(p.lat / 1e7, MapSheet.PLACE_CELL), MapSheet.column(p.lon / 1e7, MapSheet.PLACE_CELL));
    }

    /** The places by cell, the important ones of each first; their names; the words to find them by. */
    private void writePlaces(Out o, int[] counts) throws IOException {
        places.sort((a, b) -> {
            int c = Integer.compare(cell(a), cell(b));
            return c != 0 ? c : Integer.compare(a.kind, b.kind);
        });
        Map<String, Integer> numbers = new HashMap<>();
        List<byte[]> names = new ArrayList<>();
        numbers.put("", 0);
        names.add(new byte[0]);
        Ints cells = new Ints();
        Map<String, Ints> words = new HashMap<>();
        for (int i = 0; i < places.size(); i++) {
            Entry p = places.get(i);
            int cell = cell(p);
            if (cells.size == 0 || cells.a[cells.size - 2] != cell) {
                cells.add(cell);
                cells.add(i);
            }
            o.i(p.kind);
            o.i(p.lat);
            o.i(p.lon);
            for (String s : new String[]{p.name, p.detail}) {
                Integer n = numbers.get(s);
                if (n == null) {
                    numbers.put(s, n = names.size());
                    names.add(s.getBytes(StandardCharsets.UTF_8));
                }
                o.i(n);
            }
            if (p.kind == MapPlace.ROAD_NUMBER) continue;
            for (String w : new HashSet<>(MapSearch.words(p.name))) words.computeIfAbsent(w, k -> new Ints()).add(i);
        }
        counts[12] = places.size();
        counts[13] = cells.size / 2;
        cells.add(Integer.MAX_VALUE);
        cells.add(places.size());
        for (int i = 0; i < cells.size; i++) o.i(cells.a[i]);
        numbers.clear();

        counts[14] = names.size();
        counts[15] = texts(names, o);

        List<Map.Entry<byte[], Ints>> sorted = new ArrayList<>(words.size());
        for (Map.Entry<String, Ints> w : words.entrySet()) {
            sorted.add(Map.entry(w.getKey().getBytes(StandardCharsets.UTF_8), w.getValue()));
        }
        words.clear();
        sorted.sort((a, b) -> MapSheet.compare(a.getKey(), b.getKey()));
        List<byte[]> keys = new ArrayList<>(sorted.size());
        for (Map.Entry<byte[], Ints> w : sorted) keys.add(w.getKey());
        counts[16] = keys.size();
        counts[17] = texts(keys, o);
        int n = 0;
        o.i(0);
        for (Map.Entry<byte[], Ints> w : sorted) o.i(n += w.getValue().size);
        for (Map.Entry<byte[], Ints> w : sorted) {
            for (int i = 0; i < w.getValue().size; i++) o.i(w.getValue().a[i]);
        }
        counts[18] = n;
    }

    /** Where each text starts, then the texts; returns their bytes. */
    private static int texts(List<byte[]> texts, Out o) throws IOException {
        int n = 0;
        o.i(0);
        for (byte[] t : texts) o.i(n += t.length);
        for (byte[] t : texts) o.bytes(t, t.length);
        o.pad();
        return n;
    }

    // ------------------------------------------------------------------ what the tags say

    /** The area or line a tag describes, 0 for none to be drawn. */
    static int shapeOf(String key, String val) {
        switch (key) {
            case "landuse":
                switch (val) {
                    case "residential": case "industrial": case "commercial": case "retail": return MapSheet.BUILT_UP;
                    case "forest": return MapSheet.WOOD;
                    case "reservoir": case "basin": return MapSheet.WATER;
                    default: return 0;
                }
            case "natural":
                switch (val) {
                    case "wood": return MapSheet.WOOD;
                    case "water": return MapSheet.WATER;
                    case "glacier": return MapSheet.ICE;
                    case "coastline": return MapSheet.COAST;
                    default: return 0;
                }
            case "waterway":
                switch (val) {
                    case "river": case "canal": return MapSheet.RIVER;
                    case "stream": return MapSheet.STREAM;
                    case "riverbank": return MapSheet.WATER;
                    default: return 0;
                }
            case "railway":
                return val.equals("rail") || val.equals("narrow_gauge") || val.equals("light_rail") ? MapSheet.RAIL : 0;
            default:
                return 0;
        }
    }

    /** Whether a tag of this key can make a place. */
    static boolean placeKey(String key) {
        switch (key) {
            case "place": case "amenity": case "tourism": case "shop": case "mountain_pass": case "natural": case "railway": return true;
            default: return false;
        }
    }

    /** The kind of place a tag describes, 0 for none. */
    static int kindOf(String key, String val) {
        switch (key + "=" + val) {
            case "place=city": return MapPlace.CITY;
            case "place=town": return MapPlace.TOWN;
            case "place=village": return MapPlace.VILLAGE;
            case "place=suburb": case "place=quarter": return MapPlace.SUBURB;
            case "place=hamlet": return MapPlace.HAMLET;
            case "amenity=fuel": return MapPlace.FUEL;
            case "amenity=restaurant": case "amenity=fast_food": case "amenity=biergarten": case "amenity=pub": return MapPlace.FOOD;
            case "amenity=cafe": case "amenity=ice_cream": return MapPlace.CAFE;
            case "amenity=hospital": return MapPlace.HOSPITAL;
            case "amenity=pharmacy": return MapPlace.PHARMACY;
            case "amenity=toilets": return MapPlace.TOILETS;
            case "tourism=hotel": case "tourism=guest_house": case "tourism=motel": case "tourism=hostel":
            case "tourism=alpine_hut": return MapPlace.STAY;
            case "tourism=camp_site": return MapPlace.CAMPING;
            case "tourism=viewpoint": return MapPlace.VIEWPOINT;
            case "tourism=attraction": case "tourism=museum": return MapPlace.SIGHT;
            case "shop=motorcycle": case "shop=motorcycle_repair": case "shop=car_repair": case "shop=tyres": return MapPlace.WORKSHOP;
            case "mountain_pass=yes": return MapPlace.PASS;
            case "natural=peak": return MapPlace.PEAK;
            case "railway=station": return MapPlace.STATION;
            default: return 0;
        }
    }

    /** Which of two kinds a thing with both tags is: a settlement first, a peak or station last. */
    static int better(int a, int b) {
        if (a == 0 || b == 0) return a + b;
        return rank(a) <= rank(b) ? a : b;
    }

    private static int rank(int kind) {
        return kind <= MapPlace.HAMLET ? 0 : kind == MapPlace.PASS ? 2 : kind == MapPlace.PEAK || kind == MapPlace.STATION ? 3 : 1;
    }

    /** Worth a place without a name. */
    static boolean nameless(int kind) {
        return kind == MapPlace.FUEL || kind == MapPlace.TOILETS || kind == MapPlace.CAMPING || kind == MapPlace.VIEWPOINT;
    }

    /** What stands beside the name of a pass or a peak: "858 m". */
    static String height(int kind, String ele) {
        if (kind != MapPlace.PASS && kind != MapPlace.PEAK) return "";
        int v = PbfImporter.maxspeedKmh(ele);
        return v > 0 ? v + " m" : "";
    }
}
