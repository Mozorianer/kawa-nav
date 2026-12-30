package io.github.darthbob.kawanav;

import java.util.ArrayList;
import java.util.List;

/**
 * The maneuvers of a {@link Route}: where the rider has to do something, as the dash shows it (a
 * {@link KawaProtocol} turn id) and as {@link NavText} says it.
 *
 * A junction only gets a maneuver when there is a choice to make: following the only road on, the
 * obviously straight one, or the same road past side roads ({@link #goesOn}) says nothing. Roundabouts
 * are one maneuver with the exit number and the direction they are driven in; link roads become ramps,
 * exits and merges, short ones at a crossing the turn they are part of.
 *
 * Plain Java.
 */
public final class Instructions {
    private Instructions() {}

    public enum Kind { DEPART, CONTINUE, SLIGHT, TURN, SHARP, U_TURN, KEEP, RAMP, EXIT, MERGE, ROUNDABOUT, VIA, ARRIVE }

    public static final class Maneuver {
        public final Kind kind;
        /** -1 left, 1 right, 0 none. */
        public final int side;
        /** Roundabout exit (1 = first), or the via point's number (1 = first); 0 otherwise. */
        public final int number;
        /** Distance from the route's start. */
        public final double at;
        /** {@link KawaProtocol} turn id for the dash. */
        public final int turn;
        /** The road taken ("" when it has no name or ref). */
        public final String road;
        /** The same, short for the ear: its name, or its number when it has none. */
        public final String voiceRoad;

        Maneuver(Kind kind, int side, int number, double at, int turn, String road) {
            this(kind, side, number, at, turn, road, road);
        }

        Maneuver(Kind kind, int side, int number, double at, int turn, String road, String voiceRoad) {
            this.kind = kind;
            this.side = side;
            this.number = number;
            this.at = at;
            this.turn = turn;
            this.road = road;
            this.voiceRoad = voiceRoad;
        }

        @Override
        public String toString() {
            return String.format(java.util.Locale.ROOT, "%.0f m %s%s%s%s", at, kind,
                    side < 0 ? " left" : side > 0 ? " right" : "", number > 0 ? " " + number : "",
                    road.isEmpty() ? "" : " → " + road);
        }
    }

    /** Below this change of direction (degrees) the road goes straight on. */
    static final double STRAIGHT = 30;
    /** Two maneuvers this close (metres) on the same side are one (a dual carriageway's two halves). */
    static final double MERGE_M = 25;
    /** A link road up to this long between two ordinary roads is a turning lane, not a ramp. */
    static final double TURN_LANE_M = 200;

    public static List<Maneuver> of(RouteGraph g, Route r, boolean leftHandTraffic) {
        List<Maneuver> list = new ArrayList<>();
        int n = r.states.length;
        list.add(new Maneuver(Kind.DEPART, 0, 0, 0, 42, n > 0 ? road(g, RouteGraph.edgeOf(r.states[0])) : "",
                n > 0 ? voiceRoad(g, RouteGraph.edgeOf(r.states[0])) : ""));
        int[] out = new int[g.degreeBound()];
        int via = 0;
        for (int i = 1; i < n; i++) {
            int prev = r.states[i - 1], cur = r.states[i];
            double at = r.stateFrom[i];
            while (via < r.vias.length - 1 && r.vias[via] <= at + 0.5) {
                if (!r.hidesVia(via)) list.add(via(r, via));
                via++;
            }
            // a via point in the middle of a road: the same road on in the same direction, no turn
            if (prev == cur) continue;
            int pe = RouteGraph.edgeOf(prev), ce = RouteGraph.edgeOf(cur);
            int pf = g.flags(pe), cf = g.flags(ce);
            boolean prb = RouteGraph.roundabout(pf), crb = RouteGraph.roundabout(cf);

            if (crb && !prb) {
                // a roundabout: count the exits one could take until the one the route takes
                int exits = 0;
                double turnSum = 0;
                int j = i;
                for (; j < n && RouteGraph.roundabout(g.flags(RouteGraph.edgeOf(r.states[j]))); j++) {
                    int s = r.states[j];
                    turnSum += RoadNetwork.angleDiff(g.startBearing(s), g.endBearing(s));
                    if (j > i) turnSum += RoadNetwork.angleDiff(g.endBearing(r.states[j - 1]), g.startBearing(s));
                    if (hasExit(g, g.to(s), out)) exits++;
                }
                boolean ccw = turnSum < 0;
                int exit = Math.max(1, Math.min(12, exits));
                int way = j < n ? RouteGraph.edgeOf(r.states[j]) : -1;
                list.add(new Maneuver(Kind.ROUNDABOUT, 0, exit, at, ccw ? 29 + exit : 17 + exit,
                        way < 0 ? "" : road(g, way), way < 0 ? "" : voiceRoad(g, way)));
                i = j; // the ring and the way out are part of it
                continue;
            }
            if (crb) continue;

            int node = g.from(cur);
            int inBearing = g.endBearing(prev);
            double angle = pe == ce ? 180 : RoadNetwork.angleDiff(inBearing, g.startBearing(cur));
            int side = angle < 0 ? -1 : 1;
            int pcls = RouteGraph.roadClass(pf), ccls = RouteGraph.roadClass(cf);
            boolean fromFast = isFast(pcls), toFast = isFast(ccls);
            boolean toLink = RouteGraph.isLink(ccls) && !RouteGraph.isLink(pcls);
            boolean links = RouteGraph.isLink(ccls) || RouteGraph.isLink(pcls);
            boolean same = sameRoad(g, pe, ce);
            int least = Math.max(rank(pcls), rank(ccls)) + 2;
            // the other ways one could take here: all of them, those that matter, and where the road ridden on goes
            int k = g.out(node, out);
            List<Double> alts = new ArrayList<>(), rivals = new ArrayList<>();
            boolean leaves = false;
            for (int a = 0; a < k; a++) {
                int x = out[a];
                int xe = RouteGraph.edgeOf(x);
                if (xe == pe || x == cur || !g.allowed(x) || RouteGraph.access(g.flags(xe)) == 2) continue;
                double turn = RoadNetwork.angleDiff(inBearing, g.startBearing(x));
                int xcls = RouteGraph.roadClass(g.flags(xe));
                // past the ramps and exits of the road ridden on
                if (!links && RouteGraph.isLink(xcls) && (same || Math.abs(angle) < 40)) continue;
                alts.add(turn);
                if (rank(xcls) < least) rivals.add(turn);
                if (!same && Math.abs(turn) < 60 && sameRoad(g, pe, xe)) leaves = true;
            }
            int named = roadAfter(g, r, i);
            Kind kind;
            if (pe == ce) {
                kind = Kind.U_TURN;
                side = leftHandTraffic ? 1 : -1;
            } else if (toLink && !fromFast && turnLane(g, r, i, out) > 0) {
                // the turn at a crossing, taken on a lane of its own
                int j = turnLane(g, r, i, out);
                int way = RouteGraph.edgeOf(r.states[j]);
                double whole = RoadNetwork.angleDiff(inBearing, g.startBearing(r.states[j]));
                double a = Math.abs(whole);
                i = j;
                if (a < 40 && sameRoad(g, pe, way)) continue;
                kind = a < 40 ? Kind.KEEP : a < 55 ? Kind.SLIGHT : a < 125 ? Kind.TURN : Kind.SHARP;
                side = a < 40 ? sideAmong(angle, alts) : whole < 0 ? -1 : 1;
                named = way;
            } else if (toLink && fromFast) {
                kind = Kind.EXIT;
                side = sideAmong(angle, alts);
            } else if (toLink) {
                if (alts.isEmpty()) continue;
                kind = Kind.RAMP;
                side = sideAmong(angle, alts);
            } else if (RouteGraph.isLink(pcls) && !RouteGraph.isLink(ccls) && toFast) {
                // the ramp said already where it leads
                Maneuver ramp = list.get(list.size() - 1);
                if ((ramp.kind == Kind.RAMP || ramp.kind == Kind.EXIT || ramp.kind == Kind.KEEP)
                        && !ramp.road.isEmpty() && ramp.road.equals(road(g, ce))) continue;
                kind = Kind.MERGE;
            } else if (alts.isEmpty()) {
                continue;
            } else {
                double a = Math.abs(angle);
                if (!leaves && goesOn(a, same, nearest(rivals), nearest(alts))) continue;
                if (a < STRAIGHT || a < 40 && nearest(alts) < 40) {
                    kind = Kind.KEEP;
                    side = sideAmong(angle, alts);
                } else if (a < 55) {
                    kind = Kind.SLIGHT;
                } else if (a < 125) {
                    kind = Kind.TURN;
                } else if (a < 165) {
                    kind = Kind.SHARP;
                } else {
                    kind = Kind.U_TURN;
                    side = leftHandTraffic ? 1 : -1;
                }
            }
            Maneuver last = list.get(list.size() - 1);
            if (at - last.at < MERGE_M && last.side == side && isTurn(last.kind) && isTurn(kind)) continue;
            list.add(new Maneuver(kind, side, 0, at, turnId(kind, side), road(g, named), voiceRoad(g, named)));
        }
        while (via < r.vias.length - 1) {
            if (!r.hidesVia(via)) list.add(via(r, via));
            via++;
        }
        list.add(new Maneuver(Kind.ARRIVE, 0, 0, r.length, 43, ""));
        return list;
    }

    /**
     * The way on that needs no word, {@code a} degrees from straight on: the rider stays on the road
     * and nothing that could be mistaken for it leaves there. {@code rival} is the straightest other
     * road that matters (not much smaller than the one ridden), {@code any} the straightest of all.
     */
    static boolean goesOn(double a, boolean same, double rival, double any) {
        if (a < STRAIGHT && rival >= 40) return true;
        if (rival == Double.MAX_VALUE) return a < 40 || same && a < 125 && any >= 40;
        if (same) return a < 55 && rival >= a + (a < 20 ? 10 : 25);
        return a < STRAIGHT && rival >= a + 20 || a < 55 && rival >= a + 35;
    }

    /** The angle of the straightest way, without its side. */
    private static double nearest(List<Double> angles) {
        double least = Double.MAX_VALUE;
        for (double x : angles) least = Math.min(least, Math.abs(x));
        return least;
    }

    private static boolean isFast(int roadClass) {
        return roadClass == RouteGraph.C_MOTORWAY || roadClass == RouteGraph.C_TRUNK;
    }

    /** How big a road is, 0 the motorway; its links count like the road. */
    private static int rank(int roadClass) {
        return roadClass <= RouteGraph.C_TERTIARY_LINK ? roadClass / 2 : roadClass == RouteGraph.C_UNCLASSIFIED ? 5 : 6;
    }

    /** One road by its number or its name, also where the other of the two changes. */
    static boolean sameRoad(RouteGraph g, int a, int b) {
        String name = g.name(a), ref = g.ref(a);
        if (!name.isEmpty() && name.equals(g.name(b))) return true;
        String other = g.ref(b);
        if (ref.isEmpty() || other.isEmpty()) return false;
        if (ref.equals(other)) return true;
        List<String> refs = java.util.Arrays.asList(other.split(";"));
        for (String x : ref.split(";")) if (refs.contains(x)) return true;
        return false;
    }

    /** The edge whose name says where the way leads: a link without one leads to the road after it. */
    private static int roadAfter(RouteGraph g, Route r, int i) {
        for (int j = i; j < r.states.length; j++) {
            int e = RouteGraph.edgeOf(r.states[j]);
            if (!road(g, e).isEmpty() || !RouteGraph.isLink(RouteGraph.roadClass(g.flags(e)))) return e;
        }
        return RouteGraph.edgeOf(r.states[i]);
    }

    /**
     * Where the link that begins at {@code i} ends as a turning lane does: short, without a fork, on an
     * ordinary road that can only be ridden on in the lane's direction. -1: a ramp.
     */
    private static int turnLane(RouteGraph g, Route r, int i, int[] out) {
        for (int j = i + 1; j < r.states.length && r.stateFrom[j] - r.stateFrom[i] <= TURN_LANE_M; j++) {
            int cls = RouteGraph.roadClass(g.flags(RouteGraph.edgeOf(r.states[j])));
            boolean link = RouteGraph.isLink(cls);
            if (isFast(cls) || RouteGraph.roundabout(g.flags(RouteGraph.edgeOf(r.states[j])))) return -1;
            int before = r.states[j - 1], k = g.out(g.from(r.states[j]), out);
            for (int a = 0; a < k; a++) {
                int x = out[a], e = RouteGraph.edgeOf(x);
                if (e == RouteGraph.edgeOf(before) || x == r.states[j] || !g.allowed(x) || RouteGraph.access(g.flags(e)) == 2) continue;
                if (link || Math.abs(RoadNetwork.angleDiff(g.endBearing(before), g.startBearing(x))) < 100) return -1;
            }
            if (!link) return j;
        }
        return -1;
    }

    private static Maneuver via(Route r, int i) {
        int number = r.viaNumber(i);
        return new Maneuver(Kind.VIA, 0, number, r.vias[i], 43 + Math.min(number, 12), "");
    }

    private static boolean isTurn(Kind k) {
        return k == Kind.SLIGHT || k == Kind.TURN || k == Kind.SHARP;
    }

    /** Left or right of the other ways: for forks and links, whose own angle can be near zero. */
    private static int sideAmong(double angle, List<Double> alts) {
        if (alts.isEmpty()) return angle < 0 ? -1 : 1;
        double closest = alts.get(0);
        for (double a : alts) if (Math.abs(a - angle) < Math.abs(closest - angle)) closest = a;
        return angle < closest ? -1 : 1;
    }

    /** A way off the roundabout at this node. */
    private static boolean hasExit(RouteGraph g, int node, int[] out) {
        int k = g.out(node, out);
        for (int i = 0; i < k; i++) {
            int e = RouteGraph.edgeOf(out[i]);
            int f = g.flags(e);
            if (!RouteGraph.roundabout(f) && g.allowed(out[i]) && RouteGraph.access(f) != 2) return true;
        }
        return false;
    }

    static int turnId(Kind kind, int side) {
        boolean left = side < 0;
        switch (kind) {
            case CONTINUE: return 0;
            case TURN: return left ? 1 : 2;
            case SHARP: return left ? 3 : 4;
            case SLIGHT: return left ? 5 : 6;
            case U_TURN: return left ? 7 : 8;
            case KEEP: return left ? 9 : 10;
            case RAMP: return left ? 12 : 13;
            case EXIT: return left ? 14 : 15;
            case MERGE: return left ? 16 : 17;
            case DEPART: return 42;
            case ARRIVE: return 43;
            default: return KawaProtocol.TURN_NONE;
        }
    }

    /** "SS38 Via dello Stelvio", the ref or the name alone, or "". */
    static String road(RouteGraph g, int edge) {
        String name = g.name(edge), ref = g.ref(edge);
        if (ref.isEmpty()) return name;
        if (name.isEmpty()) return ref;
        return ref + " " + name;
    }

    /** {@link #road} for the ear: "Mittenwalder Straße", "B 11". */
    static String voiceRoad(RouteGraph g, int edge) {
        String name = g.name(edge), ref = g.ref(edge);
        return name.isEmpty() ? ref.split(";")[0] : name;
    }

    /** The maneuver after the distance (the next one to do), or null past the destination. */
    public static Maneuver next(List<Maneuver> list, double at) {
        for (Maneuver m : list) if (m.at > at + 0.5 && m.kind != Kind.DEPART) return m;
        return null;
    }
}
