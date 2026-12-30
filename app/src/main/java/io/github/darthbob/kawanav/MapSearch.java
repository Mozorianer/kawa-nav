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
    private static final double[] SHOWN_FROM = {0, 7.5, 10, 10.8, 11.5, 12.5, 14};

    /** The names the map shows of an area, the most important first: at most so many. */
    static List<MapPlace> labels(MapSheet.Bounds b, double zoom, List<MapSheet> sheets, int most) {
        double gap = 70 * 360 / 256.0 / Math.pow(2, zoom); // the screen holds one name in so many degrees
        Map<Integer, List<Hit>> byKind = new HashMap<>();
        for (MapSheet s : sheets) {
            s.eachPlace(b, i -> byKind.computeIfAbsent(s.kind(i), k -> new ArrayList<>()).add(new Hit(s, i, 0)));
        }
        List<MapPlace> out = new ArrayList<>();
        for (int r = 0; r < SHOWN.length && zoom >= SHOWN_FROM[r]; r++) {
            for (int kind : SHOWN[r]) {
                double near = kind == MapPlace.ROAD_NUMBER ? gap * 0.8 : gap;
                for (Hit h : byKind.getOrDefault(kind, List.of())) {
                    if (out.size() >= most) return out;
                    double lat = h.sheet.lat(h.i), lon = h.sheet.lon(h.i), squeeze = Math.cos(Math.toRadians(lat));
                    boolean taken = false;
                    for (MapPlace q : out) {
                        if (Math.abs(q.lon - lon) < near && Math.abs(q.lat - lat) < near * squeeze * 0.45) {
                            taken = true;
                            break;
                        }
                    }
                    if (!taken) out.add(h.sheet.place(h.i));
                }
            }
        }
        return out;
    }
}
