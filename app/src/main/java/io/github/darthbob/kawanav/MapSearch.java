package io.github.darthbob.kawanav;

import java.text.Normalizer;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** Searching the offline maps: by name, around a place, and the names the map shows. Plain Java. */
final class MapSearch {
    private MapSearch() {}

    /** A place and how far it is, metres. */
    static final class Near {
        final MapPlace place;
        final double metres;

        Near(MapPlace place, double metres) {
            this.place = place;
            this.metres = metres;
        }
    }

    /** "Bad Tölzer Str." → bad, tolzer, str: lower case, without accents, ß as ss. */
    static List<String> words(String text) {
        List<String> out = new ArrayList<>();
        StringBuilder word = new StringBuilder();
        String plain = Normalizer.normalize(text.toLowerCase(Locale.ROOT), Normalizer.Form.NFD);
        for (int i = 0; i < plain.length(); ) {
            int ch = plain.codePointAt(i);
            i += Character.charCount(ch);
            if (ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9') word.append((char) ch);
            else if (ch == 'ß') word.append("ss");
            else if (ch == 'ø') word.append('o');
            else if (ch == 'æ') word.append("ae");
            else if (ch == 'œ') word.append("oe");
            else if (ch == 'ł') word.append('l');
            else if (ch == 'đ' || ch == 'ð') word.append('d');
            else if (Character.getType(ch) == Character.NON_SPACING_MARK) continue;
            else if (Character.isLetterOrDigit(ch)) word.appendCodePoint(ch);
            else {
                if (word.length() > 0) out.add(word.toString());
                word.setLength(0);
            }
        }
        if (word.length() > 0) out.add(word.toString());
        return out;
    }

    /** "Muenchen" for "München", which the maps hold as "munchen". */
    private static List<String> umlauts(List<String> words) {
        List<String> out = new ArrayList<>();
        for (String w : words) out.add(w.replace("ae", "a").replace("oe", "o").replace("ue", "u"));
        return out;
    }

    private static final class Hit {
        final MapSheet sheet;
        final int i;
        final double score;

        Hit(MapSheet sheet, int i, double score) {
            this.sheet = sheet;
            this.i = i;
            this.score = score;
        }
    }

    /**
     * The places that fit the text best, near ones first among equals ({@code near}: {lat, lon} or null).
     * A house number or postcode the maps do not know is passed over.
     */
    static List<MapPlace> find(String text, double[] near, List<MapSheet> sheets, int most) {
        List<String> all = words(text), said = new ArrayList<>();
        if (String.join("", all).length() < 2) return new ArrayList<>();
        for (String w : all) if (!Character.isDigit(w.charAt(0))) said.add(w);
        List<List<String>> tries = new ArrayList<>();
        tries.add(all);
        if (!said.isEmpty() && said.size() < all.size()) tries.add(said);
        for (List<String> t : new ArrayList<>(tries)) if (!umlauts(t).equals(t)) tries.add(umlauts(t));
        for (List<String> tokens : tries) {
            List<Hit> hits = new ArrayList<>();
            for (MapSheet s : sheets) {
                for (int[] m : s.matches(tokens)) {
                    double score = weight(s.kind(m[0])) + m[1] * 0.8;
                    if (near != null) {
                        double d = Ride.distanceM(near[0], near[1], s.lat(m[0]), s.lon(m[0]));
                        score += 0.9 * Math.log(1 + d / 5000) / Math.log(2);
                    }
                    hits.add(new Hit(s, m[0], score));
                }
            }
            if (hits.isEmpty()) continue;
            hits.sort((a, b) -> Double.compare(a.score, b.score));
            List<MapPlace> out = new ArrayList<>();
            for (Hit h : hits) {
                if (out.size() >= most) break;
                MapPlace p = h.sheet.place(h.i);
                // maps overlap at the borders, and a café is drawn as a point and as a house
                boolean twice = false;
                for (MapPlace q : out) {
                    twice |= q.kind == p.kind && q.name.equals(p.name) && Ride.distanceM(q.lat, q.lon, p.lat, p.lon) < 400;
                }
                if (!twice) out.add(p);
            }
            return out;
        }
        return new ArrayList<>();
    }

    private static double weight(int kind) {
        switch (kind) {
            case MapPlace.CITY: return 0;
            case MapPlace.TOWN: return 1.5;
            case MapPlace.VILLAGE: return 3;
            case MapPlace.STREET: return 4.5;
            default: return 4;
        }
    }

    /** The places of these kinds within so many metres, the nearest first. */
    static List<Near> around(double lat, double lon, Set<Integer> kinds, double within, List<MapSheet> sheets, int most) {
        double high = within / 111_195, wide = high / Math.max(0.1, Math.cos(Math.toRadians(lat)));
        MapSheet.Bounds b = new MapSheet.Bounds(lat - high, lon - wide, lat + high, lon + wide);
        List<Hit> hits = new ArrayList<>();
        for (MapSheet s : sheets) {
            s.eachPlace(b, i -> {
                if (!kinds.contains(s.kind(i))) return;
                double d = Ride.distanceM(lat, lon, s.lat(i), s.lon(i));
                if (d <= within) hits.add(new Hit(s, i, d));
            });
        }
        hits.sort((x, y) -> Double.compare(x.score, y.score));
        List<Near> out = new ArrayList<>();
        for (Hit h : hits) {
            if (out.size() >= most) break;
            MapPlace p = h.sheet.place(h.i);
            boolean twice = false;
            for (Near q : out) twice |= q.place.kind == p.kind && Ride.distanceM(q.place.lat, q.place.lon, p.lat, p.lon) < 60;
            if (!twice) out.add(new Near(p, h.score));
        }
        return out;
    }

    /** The town or village a place lies in or near, "" when there is none. */
    static String town(double lat, double lon, List<MapSheet> sheets) {
        List<Near> l = around(lat, lon, Set.of(MapPlace.CITY, MapPlace.TOWN, MapPlace.VILLAGE, MapPlace.HAMLET), 15_000, sheets, 1);
        return l.isEmpty() ? "" : l.get(0).place.name;
    }

    private static final int[][] SHOWN = {
            {MapPlace.CITY}, {MapPlace.TOWN}, {MapPlace.PASS, MapPlace.ROAD_NUMBER}, {MapPlace.VILLAGE},
            {MapPlace.PEAK, MapPlace.VIEWPOINT}, {MapPlace.FUEL, MapPlace.SUBURB, MapPlace.HAMLET},
            {MapPlace.WORKSHOP, MapPlace.CAFE, MapPlace.FOOD, MapPlace.STAY, MapPlace.CAMPING, MapPlace.SIGHT,
                    MapPlace.HOSPITAL, MapPlace.STATION}};
    /** From which zoom each row of {@link #SHOWN} is on the map. */
    private static final double[] SHOWN_FROM = {0, 7.5, 10, 11, 11.5, 12.5, 14};

    /** A square of the world whose names are chosen together: they stay the same however the map is moved. */
    record Block(int zoom2, int x, int y, boolean turned) {
        /** @return the zoom level of the square; {@link #zoom2} is twice the one its names are for */
        int tile() {
            return zoom2 / 2;
        }
    }

    /** The squares that make up an area; on a turned map names keep apart on every side. */
    static List<Block> blocks(MapSheet.Bounds b, double zoom, boolean turned) {
        int zoom2 = Math.max(0, (int) Math.floor(zoom * 2)), n = 1 << zoom2 / 2;
        int x0 = square(MapTiles.x(b.west), n), x1 = square(MapTiles.x(b.east), n);
        int y0 = square(MapTiles.y(Math.min(85, b.north)), n), y1 = square(MapTiles.y(Math.max(-85, b.south)), n);
        List<Block> out = new ArrayList<>();
        for (int y = y0; y <= y1; y++) for (int x = x0; x <= x1; x++) out.add(new Block(zoom2, x, y, turned));
        return out;
    }

    private static int square(double v, int n) {
        return Math.max(0, Math.min(n - 1, (int) Math.floor(v * n)));
    }

    private static MapSheet.Bounds bounds(Block k, double margin) {
        double n = 1 << k.tile();
        return new MapSheet.Bounds(lat((k.y + 1 + margin) / n), (k.x - margin) / n * 360 - 180,
                lat((k.y - margin) / n), (k.x + 1 + margin) / n * 360 - 180);
    }

    private static double lat(double y) {
        return Math.toDegrees(Math.atan(Math.sinh(Math.PI * (1 - 2 * y))));
    }

    /** The names of a square, the most important first, none over another. */
    static List<MapPlace> labels(Block block, List<MapSheet> sheets) {
        double zoom = block.zoom2 / 2.0, points = 256 * Math.pow(2, zoom);
        // what stands just outside counts too: the square beside it finds the same there
        MapSheet.Bounds around = bounds(block, 200 / (256 * Math.pow(2, zoom - block.tile()))), own = bounds(block, 0);
        Map<Integer, List<Hit>> byKind = new HashMap<>();
        for (MapSheet s : sheets) {
            s.eachPlace(around, i -> byKind.computeIfAbsent(s.kind(i), k -> new ArrayList<>()).add(new Hit(s, i, 0)));
        }
        List<Taken> taken = new ArrayList<>();
        List<MapPlace> out = new ArrayList<>();
        for (int r = 0; r < SHOWN.length && zoom >= SHOWN_FROM[r]; r++) {
            for (int kind : SHOWN[r]) {
                for (Hit h : byKind.getOrDefault(kind, List.of())) {
                    double lat = h.sheet.lat(h.i), lon = h.sheet.lon(h.i), x = MapTiles.x(lon) * points, y = MapTiles.y(lat) * points;
                    // the ground a name takes, before the name itself is read: most find none left
                    if (!free(taken, x, y, 20, 14, null, block.turned)) continue;
                    MapPlace p = h.sheet.place(h.i);
                    int letters = kind == MapPlace.FUEL ? 0 : Math.min(26, p.name.length());
                    double size = MapPlace.textSize(kind), sign = MapPlace.settlement(kind) || kind == MapPlace.ROAD_NUMBER ? 0 : 20;
                    double wide = Math.max(sign, letters * size * 0.56 + 8), high = sign + (letters > 0 ? size * 1.25 + 4 : 0);
                    String number = kind == MapPlace.ROAD_NUMBER ? p.name : null;
                    if (!free(taken, x, y, wide, high, number, block.turned)) continue;
                    taken.add(new Taken(x, y, wide, high, number));
                    if (lat > own.south && lat <= own.north && lon >= own.west && lon < own.east) out.add(p);
                }
            }
        }
        return out;
    }

    private record Taken(double x, double y, double w, double h, String number) {
    }

    private static boolean free(List<Taken> taken, double x, double y, double w, double h, String number, boolean turned) {
        for (Taken t : taken) {
            double dx = Math.abs(t.x - x), dy = Math.abs(t.y - y), gw = (t.w + w) / 2 + 14, gh = (t.h + h) / 2 + 12;
            if (number != null && number.equals(t.number) && dx < 180 && dy < 180) return false;
            if (turned ? dx * dx + dy * dy < gw * gw * 0.8 : dx < gw && dy < gh) return false;
        }
        return true;
    }

    /** The names of an area. */
    static List<MapPlace> labels(MapSheet.Bounds b, double zoom, List<MapSheet> sheets) {
        List<MapPlace> out = new ArrayList<>();
        for (Block k : blocks(b, zoom, false)) for (MapPlace p : labels(k, sheets)) if (b.contains(p.lat, p.lon)) out.add(p);
        return out;
    }
}
