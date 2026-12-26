package io.github.darthbob.kawanav;

import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Routes as Google Maps' links: reading the stops of one that was shared, and making one of a route. Such
 * a link holds the places only, not the line: whoever opens it plans the way between them anew. The iOS
 * port has the same ({@code GoogleRoute.swift}), with the same tests.
 *
 * Plain Java. A place's link is read by {@link SharedPlace}.
 */
final class GoogleRoute {
    private GoogleRoute() {}

    /** A stop of a link. Without a place and a name it is the rider's position. */
    static final class Stop {
        /** {lat, lon}, null when the link has only the name. */
        final double[] at;
        final String name;
        /** The line was pulled here on Google's map: no stop, only the way. */
        final boolean shaping;

        Stop(double[] at, String name, boolean shaping) {
            this.at = at;
            this.name = name;
            this.shaping = shaping;
        }

        boolean isPosition() {
            return at == null && name.isEmpty();
        }
    }

    /** Google Maps takes this many places between the start and the destination. */
    static final int MOST_BETWEEN = 9;
    /** Points are added to keep Google on the route's roads, but none closer together than this. */
    private static final double APART_M = 5000;

    // ------------------------------------------------------------------ reading

    /** The start, the stops and the destination of a link with directions; null when it is none. */
    static List<Stop> stops(String link) {
        if (link == null) return null;
        int s = link.indexOf("://");
        if (s < 0) return null;
        int slash = link.indexOf('/', s + 3), question = link.indexOf('?', s + 3), hash = link.indexOf('#', s + 3);
        int end = hash < 0 ? link.length() : hash;
        if (question > end) question = -1;
        String host = link.substring(s + 3, slash >= 0 ? slash : question >= 0 ? question : end).toLowerCase(Locale.ROOT);
        String query = question < 0 ? "" : link.substring(question + 1, end);
        // Google asks for its cookies first and names the link to go on to
        if (host.startsWith("consent.google.")) return stops(param(query, "continue"));
        if (!host.matches("(www\\.|maps\\.)?google\\.(com|[a-z]{2,3}|com?\\.[a-z]{2})")) return null;
        String path = slash < 0 ? "" : link.substring(slash + 1, question >= 0 && question > slash ? question : end);

        List<Stop> out = new ArrayList<>();
        String to = param(query, "destination"), old = param(query, "daddr");
        if (to != null) {
            out.add(place(param(query, "origin")));
            String between = param(query, "waypoints");
            if (between != null) for (String w : between.split("\\|")) if (!w.trim().isEmpty()) out.add(place(w.replaceFirst("^via:", "")));
            out.add(place(to));
        } else if (old != null) {
            out.add(place(param(query, "saddr")));
            for (String d : old.split("(?i)\\s+to:")) out.add(place(d));
            // where they are, one entry for each: what Google's app shares
            String known = param(query, "geocode");
            String[] at = known == null ? new String[0] : known.split(";", -1);
            for (int i = 0; i < out.size() && at.length == out.size(); i++) {
                double[] c = out.get(i).isPosition() ? null : geocode(at[i]);
                if (c != null) out.set(i, new Stop(c, out.get(i).name, false));
            }
        } else if (path.startsWith("maps/dir/")) {
            read(path.substring("maps/dir/".length()), out);
        }
        int places = 0;
        for (Stop x : out) if (!x.shaping) places++;
        return places >= 2 && !out.get(out.size() - 1).isPosition() ? out : null;
    }

    /** {@code Start/Stop/Destination/@47.1,9.5,12z/data=!4m…}: the names, and in the data where they are. */
    private static void read(String path, List<Stop> out) {
        List<String> names = new ArrayList<>();
        List<Node> blocks = new ArrayList<>();
        for (String part : path.split("/", -1)) {
            if (part.startsWith("data=")) {
                for (Node a : Node.read(decode(part.substring(5)))) {
                    if (a.id == 4) for (Node b : a.children) if (b.id == 4) for (Node c : b.children) if (c.id == 1 && c.type == 'm') blocks.add(c);
                }
                break;
            }
            if (part.startsWith("@")) continue;
            names.add(part);
        }
        // a slash at the end is no stop
        while (names.size() > Math.max(2, blocks.size()) && names.get(names.size() - 1).isEmpty()) names.remove(names.size() - 1);
        for (int i = 0; i < names.size(); i++) {
            Node block = blocks.size() == names.size() ? blocks.get(i) : null;
            Stop s = place(decode(names.get(i)));
            double[] at = block == null ? null : block.place(2);
            if (block != null && block.child(4, 'e') != null) s = new Stop(null, "", false); // "my position"
            else if (at != null) s = new Stop(at, s.name, false);
            out.add(s);
            if (block == null) continue;
            for (Node v : block.children) {
                double[] via = v.id == 3 && v.type == 'm' ? v.place(1) : null;
                if (via != null) out.add(new Stop(via, "", true));
            }
        }
    }

    private static Stop place(String text) {
        String t = text == null ? "" : text.replace('+', ' ').trim();
        String[] pair = t.split("\\s*,\\s*");
        if (pair.length == 2 && pair[0].matches("-?\\d{1,2}(\\.\\d+)?") && pair[1].matches("-?\\d{1,3}(\\.\\d+)?")) {
            double[] at = valid(Double.parseDouble(pair[0]), Double.parseDouble(pair[1]));
            if (at != null) return new Stop(at, "", false);
        }
        return new Stop(null, t.matches("(?i)(my|your|current) location|(mein|dein|aktueller) standort") ? "" : t, false);
    }

    /** Google's code for a place: latitude and longitude in millionths, each after its tag, then more. */
    private static double[] geocode(String code) {
        try {
            java.nio.ByteBuffer b = java.nio.ByteBuffer.wrap(java.util.Base64.getUrlDecoder().decode(code.trim()))
                    .order(java.nio.ByteOrder.LITTLE_ENDIAN);
            if (b.remaining() < 10 || b.get(0) != 0x15 || b.get(5) != 0x1d) return null;
            return valid(b.getInt(1) / 1e6, b.getInt(6) / 1e6);
        } catch (IllegalArgumentException e) {
            return null;
        }
    }

    private static double[] valid(double lat, double lon) {
        return Math.abs(lat) <= 90 && Math.abs(lon) <= 180 ? new double[]{lat, lon} : null;
    }

    private static String param(String query, String key) {
        for (String part : query.split("&")) {
            int eq = part.indexOf('=');
            if (eq > 0 && part.substring(0, eq).equals(key)) return decode(part.substring(eq + 1));
        }
        return null;
    }

    private static String decode(String s) {
        try {
            return URLDecoder.decode(s, StandardCharsets.UTF_8);
        } catch (IllegalArgumentException e) {
            return s;
        }
    }

    /** One entry of the link's data: {@code !2m2} holds the next two, {@code !1d9.52} is a number. */
    private static final class Node {
        final int id;
        final char type;
        final String value;
        final List<Node> children = new ArrayList<>();

        Node(int id, char type, String value) {
            this.id = id;
            this.type = type;
            this.value = value;
        }

        static List<Node> read(String data) {
            List<Node> all = new ArrayList<>();
            for (String t : data.split("!")) {
                int n = 0;
                while (n < t.length() && n < 6 && Character.isDigit(t.charAt(n))) n++;
                if (n > 0 && n < t.length()) all.add(new Node(Integer.parseInt(t.substring(0, n)), t.charAt(n), t.substring(n + 1)));
            }
            return tree(all, 0, all.size());
        }

        private static List<Node> tree(List<Node> all, int from, int to) {
            List<Node> l = new ArrayList<>();
            for (int i = from; i < to; i++) {
                Node n = all.get(i);
                l.add(n);
                if (n.type != 'm' || !n.value.matches("\\d{1,6}")) continue;
                int end = Math.min(to, i + 1 + Integer.parseInt(n.value));
                n.children.addAll(tree(all, i + 1, end));
                i = end - 1;
            }
            return l;
        }

        Node child(int id, char type) {
            for (Node c : children) if (c.id == id && c.type == type) return c;
            return null;
        }

        /** The place in child {@code id}: its longitude, then its latitude. */
        double[] place(int id) {
            Node p = child(id, 'm'), lon = p == null ? null : p.child(1, 'd'), lat = p == null ? null : p.child(2, 'd');
            if (lat == null || lon == null) return null;
            try {
                return valid(Double.parseDouble(lat.value), Double.parseDouble(lon.value));
            } catch (NumberFormatException e) {
                return null;
            }
        }
    }

    // ------------------------------------------------------------------ making

    /**
     * A link that opens the route in Google Maps: its stops, and between them points of the line, so that
     * Google's own planning keeps to it as far as {@link #MOST_BETWEEN} points can do that.
     */
    static String link(Route r) {
        List<Double> stops = new ArrayList<>();
        for (int i = 0; i + 1 < r.vias.length; i++) if (!r.hidesVia(i)) stops.add(r.vias[i]);
        StringBuilder sb = new StringBuilder("https://www.google.com/maps/dir/?api=1&travelmode=driving");
        sb.append("&origin=").append(pair(r.pointAt(0))).append("&destination=").append(pair(r.pointAt(r.length)));
        List<Double> between = between(stops, r.length);
        for (int i = 0; i < between.size(); i++) sb.append(i == 0 ? "&waypoints=" : "%7C").append(pair(r.pointAt(between.get(i))));
        return sb.toString();
    }

    /** Where the points between the start and the end lie, metres along the route: the stops, then halfway in the widest gaps. */
    static List<Double> between(List<Double> stops, double length) {
        List<Double> l = new ArrayList<>(stops);
        java.util.Collections.sort(l);
        while (l.size() > MOST_BETWEEN) l.remove(l.size() / 2);
        while (l.size() < MOST_BETWEEN) {
            double widest = 0;
            int at = 0;
            for (int i = 0; i <= l.size(); i++) {
                double gap = (i == l.size() ? length : l.get(i)) - (i == 0 ? 0 : l.get(i - 1));
                if (gap > widest + 1) {
                    widest = gap;
                    at = i;
                }
            }
            if (widest < 2 * APART_M) break;
            l.add(at, (at == 0 ? 0 : l.get(at - 1)) + widest / 2);
        }
        return l;
    }

    private static String pair(double[] p) {
        return String.format(Locale.ROOT, "%.6f%%2C%.6f", p[0], p[1]);
    }
}
