package io.github.darthbob.kawanav;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * A small OpenStreetMap extract drawn in metres like {@link TestGraphs}, written as a PBF file and read
 * by {@link PbfImporter}: what the map shows and finds. The same points and tags as the iPhone app's tests.
 */
final class TestOsm {

    private static final class Node {
        final double x, y;
        String[] tags;

        Node(double x, double y, String[] tags) {
            this.x = x;
            this.y = y;
            this.tags = tags;
        }
    }

    private final Map<String, Integer> ids = new HashMap<>();
    private final List<Node> nodes = new ArrayList<>();
    private final List<long[]> ways = new ArrayList<>();
    private final List<String[]> wayTags = new ArrayList<>();
    private final List<long[]> areas = new ArrayList<>();
    private final List<String[]> areaTags = new ArrayList<>();

    /** A node; the same place is the same node. Tags: key, value, key, value… */
    long node(double x, double y, String... tags) {
        Integer id = ids.get(x + " " + y);
        if (id == null) {
            nodes.add(new Node(x, y, tags));
            ids.put(x + " " + y, id = nodes.size());
        } else if (tags.length > 0) {
            nodes.get(id - 1).tags = tags;
        }
        return id;
    }

    /** A way through x, y, x, y…; its number, for an area. */
    long way(double[] xy, String... tags) {
        long[] refs = new long[xy.length / 2];
        for (int i = 0; i < refs.length; i++) refs[i] = node(xy[2 * i], xy[2 * i + 1]);
        ways.add(refs);
        wayTags.add(tags);
        return ways.size();
    }

    void area(long[] members, String key, String value) {
        areas.add(members);
        areaTags.add(new String[]{"type", "multipolygon", key, value});
    }

    // ------------------------------------------------------------------ the file

    private static final class Out extends ByteArrayOutputStream {
        Out number(long v) {
            while ((v & ~0x7FL) != 0) {
                write((int) (v & 0x7F | 0x80));
                v >>>= 7;
            }
            write((int) v);
            return this;
        }

        Out field(int n, byte[] b) {
            number(n << 3 | 2).number(b.length);
            write(b, 0, b.length);
            return this;
        }
    }

    private static byte[] deltas(long[] v) {
        Out o = new Out();
        long last = 0;
        for (long x : v) {
            o.number(x - last << 1 ^ x - last >> 63);
            last = x;
        }
        return o.toByteArray();
    }

    private static byte[] blob(String type, byte[] body) {
        byte[] blob = new Out().field(1, body).toByteArray();
        byte[] head = new Out().field(1, type.getBytes(StandardCharsets.UTF_8)).number(3 << 3).number(blob.length).toByteArray();
        Out o = new Out();
        for (int s = 24; s >= 0; s -= 8) o.write(head.length >> s);
        o.write(head, 0, head.length);
        o.write(blob, 0, blob.length);
        return o.toByteArray();
    }

    private final List<String> strings = new ArrayList<>(List.of(""));

    private int text(String s) {
        int i = strings.indexOf(s);
        if (i >= 0) return i;
        strings.add(s);
        return strings.size() - 1;
    }

    private byte[] tags(String[] tags, int from) {
        Out o = new Out();
        for (int i = from; i < tags.length; i += 2) o.number(text(tags[i]));
        return o.toByteArray();
    }

    private byte[] block(byte[] group) {
        Out table = new Out();
        for (String s : strings) table.field(1, s.getBytes(StandardCharsets.UTF_8));
        return blob("OSMData", new Out().field(1, table.toByteArray()).field(2, group).toByteArray());
    }

    byte[] pbf() {
        Out file = new Out();
        file.writeBytes(blob("OSMHeader", new Out().field(4, "Sort.Type_then_ID".getBytes(StandardCharsets.UTF_8)).toByteArray()));
        long[] id = new long[nodes.size()], la = new long[id.length], lo = new long[id.length];
        Out kv = new Out();
        for (int i = 0; i < id.length; i++) {
            Node n = nodes.get(i);
            id[i] = i + 1;
            la[i] = TestGraphs.lat7(n.y);
            lo[i] = TestGraphs.lon7(n.x);
            for (String t : n.tags) kv.number(text(t));
            kv.number(0);
        }
        file.writeBytes(block(new Out().field(2, new Out().field(1, deltas(id)).field(8, deltas(la)).field(9, deltas(lo))
                .field(10, kv.toByteArray()).toByteArray()).toByteArray()));
        Out group = new Out();
        for (int i = 0; i < ways.size(); i++) {
            group.field(3, new Out().number(1 << 3).number(i + 1).field(2, tags(wayTags.get(i), 0)).field(3, tags(wayTags.get(i), 1))
                    .field(8, deltas(ways.get(i))).toByteArray());
        }
        file.writeBytes(block(group.toByteArray()));
        group = new Out();
        for (int i = 0; i < areas.size(); i++) {
            Out types = new Out();
            for (int k = 0; k < areas.get(i).length; k++) types.number(1);
            group.field(4, new Out().number(1 << 3).number(i + 1).field(2, tags(areaTags.get(i), 0)).field(3, tags(areaTags.get(i), 1))
                    .field(9, deltas(areas.get(i))).field(10, types.toByteArray()).toByteArray());
        }
        if (!areas.isEmpty()) file.writeBytes(block(group.toByteArray()));
        return file.toByteArray();
    }

    /** The region's folder with its graph and sheet. */
    File build() throws Exception {
        File dir = Files.createTempDirectory("osm").toFile(), file = new File(dir, "test.osm.pbf"), poly = new File(dir, "test.poly");
        Files.write(file.toPath(), pbf());
        Files.write(poly.toPath(), "test\n1\n10 45\n12 45\n12 47\n10 47\n10 45\nEND\nEND\n".getBytes(StandardCharsets.UTF_8));
        File out = new File(dir, "routing");
        convert(file, poly, dir, out);
        return out;
    }

    static void convert(File pbf, File poly, File dir, File out) throws Exception {
        new PbfImporter(pbf, PbfImporter.Polygon.read(poly), new RoadStore(new File(dir, "tiles")), new File(dir, "tmp"),
                new PbfImporter.Progress() {
                    public void status(String s) {}

                    public boolean cancelled() {
                        return false;
                    }
                }).routingTo(out).run();
    }
}
