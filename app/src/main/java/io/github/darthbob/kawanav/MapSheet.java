package io.github.darthbob.kawanav;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.IntConsumer;

/**
 * What a region's map shows and knows besides its roads: woods, water, built-up areas and railways to
 * draw, roads made simple for a look from far away, and the names to search for. Written by {@link
 * MapSheetBuilder} next to the routing graph and mapped read-only into memory. The same file as the
 * iPhone app's (MapSheet.swift). Plain Java; safe to read from several threads.
 */
public final class MapSheet {

    /** The file in the region's routing folder. */
    static final String FILE = "map.sheet";
    static final int MAGIC = 0x4B415748, FORMAT = 1, HEADER_INTS = 32, PLACE_INTS = 5;

    // what a shape is; a road has the class and WINDING or UNPAVED in the same byte
    static final int BUILT_UP = 1, WOOD = 2, WATER = 3, ICE = 4, RIVER = 10, STREAM = 11, RAIL = 12, COAST = 13,
            ROAD = 128, WINDING = 64, UNPAVED = 32;

    static boolean isArea(int shape) {
        return shape < 10;
    }

    // how exact shapes are, for near, middle and far
    static final int NEAR = 0, MIDDLE = 1, FAR = 2;
    /** The grid's cells, degrees. */
    static final double[] CELL = {0.03, 0.25, 2};
    /** Metres a line may be off. */
    static final double[] TOLERANCE = {4, 40, 250};
    /** Square metres an area has to have. */
    static final double[] SMALLEST = {1500, 60_000, 2_500_000};
    /** Cells of the places' grid, degrees. */
    static final double PLACE_CELL = 0.05;

    static int row(double lat, double cell) {
        return (int) Math.floor((lat + 90) / cell);
    }

    static int column(double lon, double cell) {
        return (int) Math.floor((lon + 180) / cell);
    }

    static int id(int row, int column) {
        return row * 100_000 + column;
    }

    /** An area in degrees. */
    static final class Bounds {
        final double south, west, north, east;

        Bounds(double south, double west, double north, double east) {
            this.south = south;
            this.west = west;
            this.north = north;
            this.east = east;
        }

        boolean contains(double lat, double lon) {
            return lat >= south && lat <= north && lon >= west && lon <= east;
        }
    }

    interface ShapeSink {
        /** A shape and its lines, {lat, lon, lat, lon…} in 1e-5 degrees. */
        void shape(int kind, List<int[]> lines);
    }

    private final ByteBuffer b;
    /** Number of entries of each part, and where the parts start (bytes). */
    private final int[] c, at;

    /** The parts of the file in their order, in bytes each. Every one starts at a multiple of four. */
    static long[] sizes(int[] c) {
        long[] s = new long[20];
        int n = 0;
        for (int l = 0; l < 3; l++) { // shapes, cells, shapes of the cells, bytes
            s[n++] = (c[l * 4] + 1L) * 4;
            s[n++] = (c[l * 4 + 1] + 1L) * 8;
            s[n++] = c[l * 4 + 2] * 4L;
            s[n++] = (c[l * 4 + 3] + 3L) / 4 * 4;
        }
        s[n++] = (long) c[12] * PLACE_INTS * 4; // places, their cells, names, bytes of them, words, bytes of them, postings
        s[n++] = (c[13] + 1L) * 8;
        s[n++] = (c[14] + 1L) * 4;
        s[n++] = (c[15] + 3L) / 4 * 4;
        s[n++] = (c[16] + 1L) * 4;
        s[n++] = (c[17] + 3L) / 4 * 4;
        s[n++] = (c[16] + 1L) * 4;
        s[n] = c[18] * 4L;
        return s;
    }

    /** The sheet of a region's routing folder, or null when it has none (an older download) or it is broken. */
    static MapSheet open(File dir) {
        File f = new File(dir, FILE);
        if (!f.exists()) return null;
        try (RandomAccessFile raf = new RandomAccessFile(f, "r"); FileChannel ch = raf.getChannel()) {
            if (ch.size() < HEADER_INTS * 4 || ch.size() > Integer.MAX_VALUE) return null;
            return new MapSheet(ch.map(FileChannel.MapMode.READ_ONLY, 0, ch.size()));
        } catch (IOException | IllegalArgumentException e) {
            Logger.log("Offline: a region's map is unreadable: " + e);
            return null;
        }
    }

    private MapSheet(ByteBuffer file) {
        b = file.order(ByteOrder.LITTLE_ENDIAN);
        if (b.getInt(0) != MAGIC || b.getInt(4) != FORMAT) throw new IllegalArgumentException("not a map of this version");
        c = new int[19];
        for (int i = 0; i < c.length; i++) {
            c[i] = b.getInt(8 + i * 4);
            if (c[i] < 0) throw new IllegalArgumentException("broken map");
        }
        long[] sizes = sizes(c);
        at = new int[sizes.length];
        long pos = HEADER_INTS * 4;
        for (int i = 0; i < sizes.length; i++) {
            at[i] = (int) Math.min(Integer.MAX_VALUE, pos);
            pos += sizes[i];
        }
        if (pos != b.limit()) throw new IllegalArgumentException("incomplete map");
    }

    private int i(int part, int index) {
        return b.getInt(at[part] + index * 4);
    }

    /** The entries {from, to} of a cell in a sorted list of (cell, first entry), or null. */
    private int[] find(int id, int part, int count) {
        int lo = 0, hi = count - 1;
        while (lo <= hi) {
            int mid = (lo + hi) >>> 1, k = i(part, mid * 2);
            if (k == id) return new int[]{i(part, mid * 2 + 1), i(part, mid * 2 + 3)};
            if (k < id) lo = mid + 1;
            else hi = mid - 1;
        }
        return null;
    }

    // ------------------------------------------------------------------ shapes

    /** Reads the numbers of a shape. */
    private final class Reader {
        int pos;
        final int end;

        Reader(int pos, int end) {
            this.pos = pos;
            this.end = end;
        }

        int number() {
            int r = 0;
            for (int shift = 0; pos < end; shift += 7) {
                byte x = b.get(pos++);
                r |= (x & 0x7F) << shift;
                if (x >= 0) break;
            }
            return r;
        }

        int signed() {
            int v = number();
            return (v >>> 1) ^ -(v & 1);
        }
    }

    /** Hands out every shape that may touch the bounds, once. */
    void eachShape(int level, Bounds a, ShapeSink use) {
        int part = level * 4, cells = c[part + 1];
        if (cells == 0) return;
        double cell = CELL[level];
        Set<Integer> seen = new HashSet<>();
        for (int r = row(a.south, cell); r <= row(a.north, cell); r++) {
            for (int col = column(a.west, cell); col <= column(a.east, cell); col++) {
                int[] list = find(id(r, col), part + 1, cells);
                if (list == null) continue;
                for (int k = list[0]; k < list[1]; k++) {
                    int n = i(part + 2, k);
                    if (!seen.add(n)) continue;
                    Reader p = new Reader(at[part + 3] + i(part, n), at[part + 3] + i(part, n + 1));
                    int kind = p.number(), la = 0, lo = 0;
                    List<int[]> lines = new ArrayList<>(1);
                    while (p.pos < p.end) {
                        int[] line = new int[2 * Math.max(0, Math.min(p.number(), p.end - p.pos))];
                        for (int j = 0; j < line.length; j += 2) {
                            line[j] = la += p.signed();
                            line[j + 1] = lo += p.signed();
                        }
                        lines.add(line);
                    }
                    use.shape(kind, lines);
                }
            }
        }
    }

    /** The map shows the land around this place (within some kilometres). */
    boolean covers(double lat, double lon) {
        double cell = CELL[NEAR];
        int r = row(lat, cell), col = column(lon, cell);
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) if (find(id(r + dy, col + dx), NEAR * 4 + 1, c[1]) != null) return true;
        }
        // open country without a wood or a village: the bigger roads
        return find(id(row(lat, CELL[MIDDLE]), column(lon, CELL[MIDDLE])), MIDDLE * 4 + 1, c[5]) != null;
    }

    // ------------------------------------------------------------------ places

    private int place(int i, int field) {
        return i(12, i * PLACE_INTS + field);
    }

    int kind(int i) {
        return place(i, 0);
    }

    double lat(int i) {
        return place(i, 1) / 1e7;
    }

    double lon(int i) {
        return place(i, 2) / 1e7;
    }

    private byte[] raw(int fromPart, int bytesPart, int n) {
        int from = i(fromPart, n), to = i(fromPart, n + 1);
        byte[] out = new byte[to - from];
        for (int k = 0; k < out.length; k++) out[k] = b.get(at[bytesPart] + from + k);
        return out;
    }

    private String name(int n) {
        return new String(raw(14, 15, n), StandardCharsets.UTF_8);
    }

    MapPlace place(int i) {
        return new MapPlace(kind(i), name(place(i, 3)), name(place(i, 4)), lat(i), lon(i));
    }

    void eachPlace(Bounds a, IntConsumer use) {
        for (int r = row(a.south, PLACE_CELL); r <= row(a.north, PLACE_CELL); r++) {
            for (int col = column(a.west, PLACE_CELL); col <= column(a.east, PLACE_CELL); col++) {
                int[] list = find(id(r, col), 13, c[13]);
                if (list == null) continue;
                for (int i = list[0]; i < list[1]; i++) if (a.contains(lat(i), lon(i))) use.accept(i);
            }
        }
    }

    /** Bytes in their order, as {@link MapSheetBuilder} sorts the words. */
    static int compare(byte[] a, byte[] b) {
        return Arrays.compareUnsigned(a, b);
    }

    private static boolean starts(byte[] word, byte[] with) {
        return word.length >= with.length && Arrays.equals(word, 0, with.length, with, 0, with.length);
    }

    /**
     * Entries that have every word of the search in their name or their town, at least one in the name:
     * {place, extra}, extra being how much of the name nobody asked for.
     */
    List<int[]> matches(List<String> tokens) {
        List<int[]> out = new ArrayList<>();
        Set<Integer> seen = new HashSet<>();
        Map<Integer, List<String>> folded = new HashMap<>();
        for (String token : tokens) {
            byte[] with = token.getBytes(StandardCharsets.UTF_8);
            int lo = 0, hi = c[16];
            while (lo < hi) { // the first word not before the token
                int mid = (lo + hi) >>> 1;
                if (compare(raw(16, 17, mid), with) < 0) lo = mid + 1;
                else hi = mid;
            }
            int looked = 0;
            for (int w = lo; w < c[16] && looked < 60_000 && starts(raw(16, 17, w), with); w++) {
                for (int p = i(18, w); p < i(18, w + 1); p++) {
                    looked++;
                    int i = i(19, p);
                    if (!seen.add(i)) continue;
                    List<String> own = words(folded, place(i, 3));
                    List<String> town = tokens.size() > 1 ? words(folded, place(i, 4)) : List.of();
                    boolean all = true;
                    for (String t : tokens) all &= begins(own, t) || begins(town, t);
                    if (!all) continue;
                    int extra = 0;
                    for (String word : own) {
                        if (tokens.contains(word)) continue;
                        boolean begun = false;
                        for (String t : tokens) begun |= word.startsWith(t);
                        extra += begun ? 1 : 2; // a word only begun counts half
                    }
                    out.add(new int[]{i, extra});
                }
            }
        }
        return out;
    }

    private List<String> words(Map<Integer, List<String>> folded, int name) {
        return folded.computeIfAbsent(name, n -> MapSearch.words(name(n)));
    }

    private static boolean begins(List<String> words, String with) {
        for (String w : words) if (w.startsWith(with)) return true;
        return false;
    }
}
