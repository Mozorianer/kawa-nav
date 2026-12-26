package io.github.darthbob.kawanav;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * The planner's points. A to B: the start (null: the rider's position), the via points in riding order
 * and the destination. A round trip: the same start, the place it heads out to (null: any direction)
 * and the corners the last trip went through, which the rider may move. Both can lead through via
 * points; an A to B with a detour has corners too. Lives in {@link Hub#planner}, so
 * the planner shows them again when it is opened once more.
 */
public final class Waypoints {

    /** A place on the map with the name the planner shows. */
    public static final class Point {
        public final double lat, lon;
        public String name;
        /** A corner's place: it lies after so many of the {@link #vias}. */
        public int after;
        /** The name is a place's or an address (not only the nearest road's or the coordinates). */
        public boolean named;

        public Point(double lat, double lon, String name) {
            this.lat = lat;
            this.lon = lon;
            this.name = name;
        }

        public double[] latLon() {
            return new double[]{lat, lon};
        }
    }

    public boolean roundTrip;
    public Point start;
    /** Via points in riding order; an A to B has none without a destination, a round trip passes them all. */
    public final List<Point> vias = new ArrayList<>();
    public Point dest;
    public Point towards;
    public final List<Point> corners = new ArrayList<>();
    /** The rider moved or removed corners: the trip goes through them instead of being planned anew. */
    public boolean cornersEdited;
    /** An A to B this much longer than the direct way, for better roads (km). */
    public int extraKm;
    /** The draw of a round trip or a detour: "another one" changes it, the other settings keep it. */
    public long seed;
    /**
     * A ridden line the route follows ({@link TrackRoute}), from {@link #start} to {@link #dest}; null when
     * the route is planned. Moving, adding or removing a point plans anew instead ({@link #following}).
     */
    public List<double[]> track;
    /** The name of the route the line comes from. */
    public String trackName = "";
    /** The start and destination the line was opened with: another point means the rider plans anew. */
    private Point trackFrom, trackTo;

    /** Follows the line from its start to its end. */
    public void follow(List<double[]> line, String name, Point from, Point to) {
        clear();
        roundTrip = false;
        track = new ArrayList<>(line);
        trackName = name == null ? "" : name;
        start = trackFrom = from;
        dest = trackTo = to;
    }

    /**
     * True while the route follows the line: it is an A to B with the line's own start and destination and
     * no via point. Anything else forgets the line (the points stay, and the route is planned).
     */
    public boolean following() {
        if (track == null) return false;
        if (!roundTrip && start == trackFrom && dest == trackTo && vias.isEmpty()) return true;
        stopFollowing();
        return false;
    }

    /** Forgets the line: the route is planned between the same points. */
    public void stopFollowing() {
        track = null;
        trackName = "";
        trackFrom = trackTo = null;
    }

    /**
     * Start, via points and destination for the router; null while the start or the destination is missing.
     * With them the corners the rider moved or a saved route brought.
     */
    public List<double[]> forRouter(double[] here) {
        double[] s = start != null ? start.latLon() : here;
        if (s == null || dest == null) return null;
        List<double[]> l = new ArrayList<>();
        l.add(s);
        for (Point p : between(cornersEdited)) l.add(p.latLon());
        l.add(dest.latLon());
        return l;
    }

    /** The round trip through its via points and corners, back to the start; null without a start. */
    public List<double[]> forLoop(double[] here) {
        double[] s = start != null ? start.latLon() : here;
        if (s == null) return null;
        List<double[]> l = new ArrayList<>();
        l.add(s);
        for (Point p : between(true)) l.add(p.latLon());
        l.add(s);
        return l;
    }

    /** The via points in riding order, with the corners between them or without. */
    public List<Point> between(boolean withCorners) {
        List<Point> l = new ArrayList<>();
        for (int i = 0; i <= vias.size(); i++) {
            if (withCorners) for (Point c : corners) if (Math.min(c.after, vias.size()) == i) l.add(c);
            if (i < vias.size()) l.add(vias.get(i));
        }
        return l;
    }

    /** Which entries of {@link #forRouter} or {@link #forLoop} after the start are corners, as in {@link Route#corners}. */
    public boolean[] cornerFlags() {
        List<Point> l = between(true);
        boolean[] flags = new boolean[l.size() + 1];
        for (int i = 0; i < l.size(); i++) flags[i] = corners.contains(l.get(i));
        return flags;
    }

    /**
     * Takes over the points a planned route goes through ({@link Route#asked}, {@link Route#corners}): its
     * corners, and the via points in the order they are ridden. {@code named} makes a corner's point.
     */
    public void planned(Route r, java.util.function.Function<double[], Point> named) {
        List<Point> left = new ArrayList<>(vias), order = new ArrayList<>();
        corners.clear();
        for (int i = 1; i + 1 < r.asked.size(); i++) {
            double[] at = r.asked.get(i);
            if (r.hidesVia(i - 1)) {
                Point c = named.apply(at);
                c.after = order.size();
                corners.add(c);
                continue;
            }
            for (Point v : left) {
                if (v.lat != at[0] || v.lon != at[1]) continue;
                order.add(v);
                left.remove(v);
                break;
            }
        }
        if (left.isEmpty() && order.size() == vias.size()) {
            vias.clear();
            vias.addAll(order);
        }
    }

    /** A new via point where it makes the shortest detour (as the crow flies) between its neighbours. */
    public void insertVia(Point p, double[] here) {
        List<double[]> legs = new ArrayList<>();
        legs.add(start != null ? start.latLon() : here);
        for (Point v : vias) legs.add(v.latLon());
        legs.add(roundTrip ? legs.get(0) : dest != null ? dest.latLon() : null);
        int at = bestGap(legs, p.latLon()) - 1;
        vias.add(at, p);
        for (Point c : corners) if (c.after > at) c.after++;
    }

    public void removeVia(int i) {
        vias.remove(i);
        for (Point c : corners) if (c.after > i) c.after--;
    }

    /**
     * Where {@code p} goes into the ordered points (start first, destination last; an unknown one is
     * null): the index it takes, between 1 and the number of points - 1, where
     * d(before, p) + d(p, after) - d(before, after) is smallest.
     */
    static int bestGap(List<double[]> pts, double[] p) {
        int best = 1;
        double bestCost = Double.MAX_VALUE;
        for (int i = 1; i < pts.size(); i++) {
            double[] a = pts.get(i - 1), b = pts.get(i);
            double cost = (a == null ? 0 : d(a, p)) + (b == null ? 0 : d(p, b)) - (a == null || b == null ? 0 : d(a, b));
            if (cost < bestCost) {
                bestCost = cost;
                best = i;
            }
        }
        return best;
    }

    private static double d(double[] a, double[] b) {
        return Ride.distanceM(a[0], a[1], b[0], b[1]);
    }

    /**
     * Removes the destination: the last via point (if any) takes its place, so via points always lead
     * somewhere.
     */
    public void removeDest() {
        dest = vias.isEmpty() ? null : vias.remove(vias.size() - 1);
    }

    /**
     * Rides it the other way round. With the rider's position as the start, the destination becomes where
     * the rider is now. Returns false when that is not known.
     */
    public boolean reverse(double[] here, String hereName) {
        if (dest == null) return false;
        Point s = start;
        if (s == null) {
            if (here == null) return false;
            s = new Point(here[0], here[1], hereName);
        }
        start = dest;
        dest = s;
        Collections.reverse(vias);
        Collections.reverse(corners);
        for (Point c : corners) c.after = vias.size() - c.after;
        if (track != null && start == trackTo && dest == trackFrom) {
            // the same line the other way
            Collections.reverse(track);
            trackFrom = start;
            trackTo = dest;
        }
        return true;
    }

    /** Compass bearing from the round trip's start to the place it heads for; NaN for any direction. */
    public double heading(double[] here) {
        double[] s = start != null ? start.latLon() : here;
        if (s == null || towards == null) return Double.NaN;
        double dx = (towards.lon - s[1]) * Math.cos(Math.toRadians(s[0])), dy = towards.lat - s[0];
        double b = Math.toDegrees(Math.atan2(dx, dy));
        return b < 0 ? b + 360 : b;
    }

    /** Forgets the corners: the round trip is planned anew. */
    public void newLoop() {
        corners.clear();
        cornersEdited = false;
    }

    public void clear() {
        stopFollowing();
        start = null;
        vias.clear();
        dest = null;
        towards = null;
        extraKm = 0;
        newLoop();
    }
}
