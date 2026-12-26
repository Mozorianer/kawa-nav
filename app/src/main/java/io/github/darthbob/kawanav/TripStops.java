package io.github.darthbob.kawanav;

import java.util.ArrayList;
import java.util.List;
import java.util.Random;

/**
 * Trips with places the rider wants to pass, and trips that end somewhere else than they start: the
 * places are always ridden through, and where the way between them is shorter than wished, corners beside
 * it make it longer. Several such trips are tried and the best one is taken. The iOS port does the same
 * ({@code TripStops.swift}).
 *
 * Plain Java.
 */
final class TripStops {
    private TripStops() {}

    /** The most places a round trip can pass: their shortest order is worked out exactly. */
    static final int MOST = 10;
    private static final int ATTEMPTS = 7, TRIES = 4;
    /** Far apart, a search takes longer: fewer trips to choose from, and none is begun after this time. */
    private static final double FAR_M = 150_000;
    private static final long ENOUGH_MS = 10_000;

    /** A point to ride to; one that is not {@code fixed} only makes the trip longer and may be moved. */
    static final class Stop {
        final double[] at;
        final boolean fixed;

        Stop(double[] at, boolean fixed) {
            this.at = at;
            this.fixed = fixed;
        }
    }

    static Route plan(RouteGraph g, RoundTrip.Request r) throws Router.NoRouteException, Router.CancelledException {
        Router router = new Router(g);
        List<double[]> anchors = anchors(r);
        // the direct way tells whether every place has a road, and how long the detour gets
        Router.Request quick = new Router.Request(anchors, r.profile.as(RouteProfile.Kind.FASTEST));
        quick.leftHandTraffic = r.leftHandTraffic;
        quick.cancel = r.cancel;
        Route direct = router.route(quick);
        double wish = r.end == null ? r.lengthKm * 1000 : direct.length + r.extraKm * 1000;
        double tolerance = r.end == null ? wish * 0.12 : Math.max(4000, r.extraKm * 200);
        double scale = r.end == null ? wish : Math.max(20_000, r.extraKm * 2000);

        int tries = straight(anchors) > FAR_M ? TRIES / 2 : TRIES;
        long begun = System.currentTimeMillis();
        Route best = null;
        double bestScore = 0;
        for (int n = 0; n < tries; n++) {
            if (best != null && System.currentTimeMillis() - begun > ENOUGH_MS) break;
            Route route = one(g, router, r, anchors, wish, tolerance, (r.seed * 31 + n) * 7919 + 17);
            if (route == null) continue;
            double score = score(g, route, r.profile, Math.max(0, Math.abs(route.length - wish) - tolerance) / scale);
            if (best == null || score > bestScore) {
                best = route;
                bestScore = score;
            }
        }
        if (best == null) {
            best = direct;
            best.corners = new boolean[anchors.size() - 1];
        }
        best.roundTrip = r.end == null;
        return best;
    }

    /** One trip, its length brought to the wish step by step; null when the winding roads lead nowhere. */
    private static Route one(RouteGraph g, Router router, RoundTrip.Request r, List<double[]> anchors, double wish,
                             double tolerance, long seed) throws Router.CancelledException {
        RouteProfile profile = r.profile;
        Aim aim = new Aim(straight(anchors), wish);
        Route best = null;
        for (int attempt = 0; attempt < ATTEMPTS; attempt++) {
            List<Stop> stops = new ArrayList<>();
            boolean corners = false;
            for (Stop s : layOut(anchors, r.end == null, aim.metres, seed)) {
                double[] at = s.fixed ? s.at : RoundTrip.onRoad(g, router, s.at, profile);
                if (at == null) continue;
                stops.add(new Stop(at, s.fixed));
                corners |= !s.fixed;
            }
            RouteProfile milder = profile.kind == RouteProfile.Kind.FASTEST ? null
                    : profile.as(RouteProfile.Kind.values()[profile.kind.ordinal() - 1]);
            Route route;
            try {
                route = RoundTrip.cutStubs(g, router, stops, r, profile);
            } catch (Router.NoRouteException e) {
                // too far for the search on winding roads, or a corner without a way
                if (corners) aim.nearer();
                else if (milder != null) profile = milder;
                else break;
                continue;
            }
            if (best == null || Math.abs(route.length - wish) < Math.abs(best.length - wish)) best = route;
            if (Math.abs(route.length - wish) <= tolerance) break;
            if (!corners && route.length > wish) {
                if (milder == null) break;
                profile = milder;
                aim.forget();
            } else {
                aim.got(route.length, wish);
            }
        }
        return best;
    }

    /** Bends, the wished length, no road twice, no gravel, and nothing else the rider wants to avoid. */
    static double score(RouteGraph g, Route route, RouteProfile p, double excess) {
        java.util.Set<Integer> seen = new java.util.HashSet<>();
        double again = 0, rough = 0, urban = 0, bother = 0;
        for (int s : route.states) {
            int e = RouteGraph.edgeOf(s), f = g.flags(e), surface = RouteGraph.surface(f);
            double len = g.length(e);
            if (!seen.add(e)) again += len;
            if (surface >= 2 && p.avoidUnpaved || surface == 1 && p.avoidRough) rough += len;
            if ((f & RouteGraph.F_URBAN) != 0) urban += len;
            if (p.avoidObstacles) bother += g.obstacle(e);
        }
        double total = Math.max(1, route.length);
        double weight = p.kind == RouteProfile.Kind.EXTRA_CURVY ? 1 : p.kind == RouteProfile.Kind.CURVY ? 0.5 : 0;
        double bends = (route.kmByLevel[1] * 0.4 + route.kmByLevel[2] * 0.8 + route.kmByLevel[3]) * 1000 / total;
        return weight * bends - 0.5 * urban / total - 1.5 * again / total - 4 * rough / total
                - 8 * bother / Math.max(1, route.time) - 5 * excess;
    }

    /** Start, the places to pass, the end. */
    static List<double[]> anchors(RoundTrip.Request r) {
        double[] start = {r.lat, r.lon}, end = r.end != null ? r.end : start;
        List<double[]> l = new ArrayList<>();
        l.add(start);
        l.addAll(r.keepOrder ? r.vias : shortestOrder(r.vias, start, end));
        l.add(end);
        return l;
    }

    /** The places in the order with the shortest straight lines (exact, for as many as a trip can have). */
    static List<double[]> shortestOrder(List<double[]> places, double[] from, double[] to) {
        int n = places.size();
        if (n < 2 || n > MOST) return places;
        // the shortest way over each set of places that ends at one of them
        double[][] best = new double[1 << n][n];
        int[][] before = new int[1 << n][n];
        for (int set = 0; set < 1 << n; set++) {
            java.util.Arrays.fill(best[set], Double.POSITIVE_INFINITY);
            java.util.Arrays.fill(before[set], -1);
        }
        for (int i = 0; i < n; i++) best[1 << i][i] = d(from, places.get(i));
        for (int set = 1; set < 1 << n; set++) {
            for (int i = 0; i < n; i++) {
                if (best[set][i] == Double.POSITIVE_INFINITY) continue;
                for (int j = 0; j < n; j++) {
                    if ((set & 1 << j) != 0) continue;
                    double c = best[set][i] + d(places.get(i), places.get(j));
                    int next = set | 1 << j;
                    if (c < best[next][j]) {
                        best[next][j] = c;
                        before[next][j] = i;
                    }
                }
            }
        }
        int set = (1 << n) - 1, at = 0;
        for (int i = 1; i < n; i++) {
            if (best[set][i] + d(places.get(i), to) < best[set][at] + d(places.get(at), to)) at = i;
        }
        List<double[]> out = new ArrayList<>();
        while (at >= 0) {
            out.add(0, places.get(at));
            int was = before[set][at];
            set &= ~(1 << at);
            at = was;
        }
        return out;
    }

    private static double d(double[] a, double[] b) {
        return Ride.distanceM(a[0], a[1], b[0], b[1]);
    }

    static double straight(List<double[]> points) {
        double sum = 0;
        for (int i = 1; i < points.size(); i++) sum += d(points.get(i - 1), points.get(i));
        return sum;
    }

    /**
     * The anchors with corners between them, so that the straight lines come to about {@code metres}. The
     * same seed gives the same sides, so that the length alone can be changed.
     */
    static List<Stop> layOut(List<double[]> anchors, boolean closed, double metres, long seed) {
        Random rnd = new Random(seed);
        int n = anchors.size() - 1;
        double[] origin = anchors.get(0);
        double ky = 111_195.0, kx = ky * Math.cos(Math.toRadians(origin[0]));
        double[] x = new double[n + 1], y = new double[n + 1], lengths = new double[n];
        double sum = 0, area = 0;
        for (int i = 0; i <= n; i++) {
            x[i] = (anchors.get(i)[1] - origin[1]) * kx;
            y[i] = (anchors.get(i)[0] - origin[0]) * ky;
            if (i == 0) continue;
            lengths[i - 1] = d(anchors.get(i - 1), anchors.get(i));
            sum += lengths[i - 1];
            area += (x[i - 1] * y[i] - x[i] * y[i - 1]) / 2;
        }
        // a trip that comes back bulges outwards; one along a line rides out on one side and back on the other
        double coin = rnd.nextBoolean() ? 1 : -1;
        double outward = Math.abs(area) > 0.02 * sum * sum ? Math.signum(area) : coin;
        double[] side = new double[n], order = new double[n];
        double[][][] jitter = new double[n][4][2];
        for (int i = 0; i < n; i++) {
            side[i] = rnd.nextBoolean() ? 1 : -1;
            order[i] = lengths[i] * (1 + within(rnd, 0.6));
            for (double[] j : jitter[i]) {
                j[0] = within(rnd, 0.12);
                j[1] = 1 + within(rnd, 0.12);
            }
        }

        double extra = metres - sum;
        double[] share = new double[n];
        if (extra > Math.max(2000, 0.03 * sum)) {
            // a few good detours rather than a small one everywhere
            int many = Math.max(closed && n == 2 ? 2 : 1, Math.min(n, (int) (extra / 20_000) + 1));
            List<Integer> gaps = new ArrayList<>();
            for (int i = 0; i < n; i++) gaps.add(i);
            gaps.sort((a, b) -> Double.compare(order[b], order[a]));
            double all = 0;
            for (int i : gaps.subList(0, many)) all += lengths[i] + extra / many;
            for (int i : gaps.subList(0, many)) share[i] = extra * (lengths[i] + extra / many) / all;
        }
        List<Stop> out = new ArrayList<>();
        for (int i = 0; i < n; i++) {
            out.add(new Stop(anchors.get(i), true));
            if (share[i] <= 0) continue;
            // an arc of that length over the gap: half its angle, by halving
            double gap = lengths[i], length = gap + share[i], low = 0, high = Math.PI;
            for (int k = 0; k < 40; k++) {
                double m = (low + high) / 2;
                if (Math.sin(m) / m > gap / length) low = m;
                else high = m;
            }
            double half = (low + high) / 2, radius = length / 2 / half;
            double ux = gap > 1 ? (x[i + 1] - x[i]) / gap : 0, uy = gap > 1 ? (y[i + 1] - y[i]) / gap : 1;
            double s = closed ? outward : side[i], nx = uy * s, ny = -ux * s;
            int count = (length < 40_000 ? 1 : length < 120_000 ? 2 : 3) + (half > 2 ? 1 : 0);
            for (int k = 1; k <= count; k++) {
                double phi = half * (2 * (k + jitter[i][k - 1][0]) / (count + 1) - 1);
                double along = radius * Math.sin(phi), off = radius * (Math.cos(phi) - Math.cos(half)) * jitter[i][k - 1][1];
                double px = (x[i] + x[i + 1]) / 2 + along * ux + off * nx, py = (y[i] + y[i + 1]) / 2 + along * uy + off * ny;
                out.add(new Stop(new double[]{origin[0] + py / ky, origin[1] + px / kx}, false));
            }
        }
        out.add(new Stop(anchors.get(n), true));
        return out;
    }

    /** Uniform in -x..x. */
    private static double within(Random rnd, double x) {
        return (rnd.nextDouble() * 2 - 1) * x;
    }

    /**
     * Finds how long the straight lines must be for the length wished: step by step, and between two that
     * came out too short and too long, halfway.
     */
    static final class Aim {
        final double least;
        double metres;
        private double tooShort = Double.NaN, tooLong = Double.NaN;

        Aim(double least, double wish) {
            this.least = least;
            metres = Math.max(least, wish / RoundTrip.ROAD_FACTOR);
        }

        void got(double length, double wish) {
            if (length < wish) tooShort = Double.isNaN(tooShort) ? metres : Math.max(tooShort, metres);
            else tooLong = Double.isNaN(tooLong) ? metres : Math.min(tooLong, metres);
            double step = metres * Math.max(0.5, Math.min(2, wish / length));
            metres = tooShort < tooLong && (step <= tooShort || step >= tooLong) ? (tooShort + tooLong) / 2 : step;
            metres = Math.max(metres, least);
        }

        /** A corner without a way: nearer ones may have one. */
        void nearer() {
            metres = least + (metres - least) / 2;
        }

        /** Other roads, other lengths. */
        void forget() {
            tooShort = tooLong = Double.NaN;
        }
    }
}
