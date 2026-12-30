package io.github.darthbob.kawanav;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

import java.io.File;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** The offline map from an extract to what is drawn and found: the same cases as the iPhone app's MapSheetTests. */
public class MapSheetTest {

    private static final MapSheet.Bounds ALL = new MapSheet.Bounds(45.9, 10.9, 46.2, 11.3);

    private static TestOsm town() {
        TestOsm m = new TestOsm();
        m.node(0, 0, "place", "town", "name", "Bad Tölz");
        m.node(12_000, 0, "place", "village", "name", "Kochel am See");
        m.node(12_100, 50, "amenity", "fuel", "brand", "Aral");
        m.node(300, 100, "amenity", "fuel");
        m.node(400, 200, "amenity", "restaurant", "name", "Gasthof Alte Straße");
        m.node(15_000, 3000, "mountain_pass", "yes", "name", "Kesselberg", "ele", "858");
        m.way(new double[]{-500, 0, 0, 0, 500, 0}, "highway", "residential", "name", "Hauptstraße");
        m.way(new double[]{11_500, 0, 12_000, 0, 12_500, 0}, "highway", "residential", "name", "Hauptstraße");
        m.way(new double[]{500, 0, 6000, 0, 11_500, 0}, "highway", "secondary", "ref", "St 2072", "maxspeed", "100");
        return m;
    }

    private static MapSheet sheet(TestOsm m) throws Exception {
        MapSheet s = MapSheet.open(m.build());
        assertNotNull(s);
        return s;
    }

    private static List<String> names(String text, double[] near, MapSheet s) {
        List<String> out = new ArrayList<>();
        for (MapPlace p : MapSearch.find(text, near, List.of(s), 30)) out.add(p.detail.isEmpty() ? p.name : p.name + ", " + p.detail);
        return out;
    }

    private static double[] at(double x, double y) {
        return new double[]{TestGraphs.lat(y), TestGraphs.lon(x)};
    }

    @Test
    public void findsPlacesHoweverTheyAreTyped() throws Exception {
        MapSheet s = sheet(town());
        for (String t : new String[]{"Bad Tölz", "bad tolz", "Bad Toelz", "bad tö", "TÖLZ"}) {
            assertEquals(t, "Bad Tölz", names(t, null, s).get(0));
        }
        assertEquals(List.of("Kesselberg, 858 m"), names("kesselberg", null, s));
        assertEquals(List.of("Gasthof Alte Straße, Bad Tölz"), names("gasthof", null, s));
        assertEquals(List.of("Aral, Kochel am See"), names("Aral", null, s));
        for (String t : new String[]{"Paris", "", "x"}) assertEquals(List.of(), names(t, null, s));
    }

    @Test
    public void streetsBelongToTheirTownAndNearOnesComeFirst() throws Exception {
        MapSheet s = sheet(town());
        assertEquals(List.of("Hauptstraße, Kochel am See"), names("hauptstr kochel", null, s));
        assertEquals("house number and postcode are passed over", List.of("Hauptstraße, Bad Tölz"),
                names("Hauptstraße 12, 83646 Bad Tölz", null, s));
        assertEquals(List.of("Hauptstraße, Kochel am See", "Hauptstraße, Bad Tölz"), names("Hauptstrasse", at(11_000, 0), s));
        assertEquals("Hauptstraße, Bad Tölz", names("Hauptstrasse", at(100, 0), s).get(0));
        assertEquals("Kochel am See", MapSearch.town(at(11_000, 0)[0], at(11_000, 0)[1], List.of(s)));
    }

    @Test
    public void whatIsAround() throws Exception {
        MapSheet s = sheet(town());
        double[] o = at(0, 0);
        List<MapSearch.Near> fuel = MapSearch.around(o[0], o[1], Set.of(MapPlace.FUEL), 20_000, List.of(s, s), 60);
        assertEquals("each once, though two maps hold it", 2, fuel.size());
        assertEquals("", fuel.get(0).place.name);
        assertEquals("Aral", fuel.get(1).place.name);
        assertEquals(316, fuel.get(0).metres, 3);
        assertEquals(1, MapSearch.around(o[0], o[1], Set.of(MapPlace.FUEL), 1000, List.of(s), 60).size());
    }

    @Test
    public void areasOfSeveralWaysAndHoles() throws Exception {
        long before = PbfImporter.roundRefs;
        for (long round : new long[]{before, 7}) { // also in many small rounds
            PbfImporter.roundRefs = round;
            try {
                TestOsm m = town();
                // a lake whose shore is two ways, with an island
                long west = m.way(new double[]{2000, 2000, 1000, 2000, 1000, 4000, 2000, 4000});
                long east = m.way(new double[]{2000, 2000, 3000, 2000, 3000, 4000, 2000, 4000});
                long island = m.way(new double[]{1800, 2900, 2200, 2900, 2200, 3100, 1800, 3100, 1800, 2900});
                m.area(new long[]{west, east, island}, "natural", "water");
                m.way(new double[]{4000, 2000, 5000, 2000, 5000, 3000, 4000, 3000, 4000, 2000}, "landuse", "forest");
                m.way(new double[]{6000, 2000, 6010, 2000, 6010, 2010, 6000, 2000}, "landuse", "forest"); // too small to be seen
                Map<Integer, List<Integer>> shapes = new HashMap<>();
                MapSheet s = sheet(m);
                s.eachShape(MapSheet.NEAR, ALL, (kind, lines) -> {
                    List<Integer> n = new ArrayList<>();
                    for (int[] l : lines) n.add(l.length / 2);
                    Collections.sort(n);
                    shapes.put(kind, n);
                });
                assertEquals(List.of(5, 6), shapes.get(MapSheet.WATER));
                assertEquals(List.of(5), shapes.get(MapSheet.WOOD));
                assertEquals("places in every round", "Bad Tölz", names("tolz", null, s).get(0));
            } finally {
                PbfImporter.roundRefs = before;
            }
        }
    }

    @Test
    public void tilesShowWhatIsThere() throws Exception {
        File dir = town().build();
        MapSheet s = MapSheet.open(dir);
        MapPainter painter = new MapPainter(TestGraphs.open(dir), List.of(s));
        assertTrue(painter.covers(at(3000, 200)[0], at(3000, 200)[1]));
        assertFalse(painter.covers(at(100_000, 0)[0], at(100_000, 0)[1]));
        for (int z : new int[]{7, 10, 13, 16}) {
            int x = (int) (MapTiles.x(at(100, 0)[1]) * (1 << z)), y = (int) (MapTiles.y(at(100, 0)[0]) * (1 << z));
            List<MapPainter.Item> items = painter.tile(z, x, y, true);
            assertEquals("only a secondary road: from afar there is nothing, zoom " + z, z == 7, items.isEmpty());
            for (MapPainter.Item i : items) for (float[] l : i.lines) assertTrue(l.length > 2);
            assertTrue(painter.tile(z, x + 40, y, true).isEmpty());
        }
        List<String> labels = new ArrayList<>();
        for (MapPlace p : MapSearch.labels(ALL, 11, List.of(s))) labels.add(p.name);
        Collections.sort(labels);
        assertEquals(List.of("Bad Tölz", "Kesselberg", "Kochel am See", "St 2072"), labels);
    }

    /** Moving the map changes no name that stays on it, and the north gets its names as the south does. */
    @Test
    public void namesStayWhereTheMapIsMoved() throws Exception {
        TestOsm m = new TestOsm();
        m.way(new double[]{0, 0, 60_000, 0}, "highway", "secondary", "name", "A");
        for (int x = 0; x < 30; x++) for (int y = 0; y < 30; y++) m.node(x * 2000, y * 2000, "place", "town", "name", "Stadt " + x + " " + y);
        MapSheet s = sheet(m);
        List<String> all = quarter(s, 0, 1);
        assertTrue(all.size() > 10 && all.size() < 200);
        for (double from = 0; from < 0.61; from += 0.05) assertTrue(all.containsAll(quarter(s, from, from + 0.4)));
        assertTrue("each quarter has its share", quarter(s, 0.5, 1).size() * 2 > quarter(s, 0, 0.5).size());
    }

    private static List<String> quarter(MapSheet s, double from, double to) {
        double[] a = at(0, 0), z = at(60_000, 60_000);
        double h = z[0] - a[0], w = z[1] - a[1];
        List<String> out = new ArrayList<>();
        for (MapPlace p : MapSearch.labels(new MapSheet.Bounds(a[0] + h * from, a[1] + w * from, a[0] + h * to, a[1] + w * to), 10, List.of(s))) out.add(p.name);
        return out;
    }

    @Test
    public void aBrokenFileIsNoSheet() throws Exception {
        File dir = Files.createTempDirectory("sheet").toFile();
        assertNull(MapSheet.open(dir));
        byte[] b = new byte[500];
        Arrays.fill(b, (byte) 7);
        Files.write(new File(dir, MapSheet.FILE).toPath(), b);
        assertNull(MapSheet.open(dir));
    }

    // ------------------------------------------------------------------ the limit coming up

    @Test
    public void theNextLimitIsShownInTimeToEaseOff() {
        List<double[]> road = List.of(new double[]{0, 2000, 100}, new double[]{2000, 3000, 50}, new double[]{3000, 4000, 70},
                new double[]{4000, 5000, 0}, new double[]{5000, 6000, 30});
        assertNull("a kilometre away", LimitAhead.of(road, 1000, 27.8, 100));
        LimitAhead next = LimitAhead.of(road, 1700, 27.8, 100);
        assertEquals(50, next.kmh);
        assertTrue(next.lower);
        assertEquals(300, next.distance, 1);
        assertNull("slow: later is enough", LimitAhead.of(road, 1700, 8, 100));
        assertNotNull(LimitAhead.of(road, 1780, 8, 100));
        LimitAhead up = LimitAhead.of(road, 2800, 13.9, 50);
        assertEquals(70, up.kmh);
        assertFalse(up.lower);
        assertNull("nobody knows what comes: nothing is said", LimitAhead.of(road, 3900, 19, 70));
        assertNull(LimitAhead.of(road, 5500, 8, 30));
    }
}
