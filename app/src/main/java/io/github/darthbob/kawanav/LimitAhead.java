package io.github.darthbob.kawanav;

import java.util.List;

/**
 * The next speed limit on the road, shown early enough to reach it by easing off. The same rule as the
 * iPhone app's (RoadReport.limitAhead). Plain Java.
 */
public final class LimitAhead {

    /** Shown this many seconds before it, at least {@link #LEAST_M}. */
    private static final double SECONDS = 12, LEAST_M = 250;
    /** Shorter pieces are gaps in the data, no signs. */
    private static final double SHORTEST_M = 40;
    /** Easing off, not braking: m/s². */
    private static final double EASING = 1.2;
    /** How much of the road has to be looked at. */
    static final double LOOK_M = 2500;

    public final int kmh;
    /** Metres to where it begins. */
    public final double distance;
    public final boolean lower;

    private LimitAhead(int kmh, double distance, boolean lower) {
        this.kmh = kmh;
        this.distance = distance;
        this.lower = lower;
    }

    /**
     * @param limits  {from, to, km/h} along the road, one after the other, 0 where nobody knows the limit
     * @param along   where the rider is, in the same metres
     * @param speed   m/s
     * @param current the limit where the rider is, 0: unknown
     * @return null while the next one is far away, unknown or the same
     */
    static LimitAhead of(List<double[]> limits, double along, double speed, int current) {
        for (double[] l : limits) {
            if (l[0] <= along || l[1] - l[0] < SHORTEST_M) continue;
            int kmh = (int) l[2];
            if (kmh == current) continue;
            if (kmh <= 0) return null;
            double distance = l[0] - along, goal = kmh / 3.6;
            double reach = Math.max(LEAST_M, speed * SECONDS);
            if (speed > goal) reach = Math.max(reach, speed * 3 + (speed * speed - goal * goal) / (2 * EASING));
            boolean lower = current > 0 ? kmh < current : speed > goal;
            return distance <= reach ? new LimitAhead(kmh, distance, lower) : null;
        }
        return null;
    }
}
