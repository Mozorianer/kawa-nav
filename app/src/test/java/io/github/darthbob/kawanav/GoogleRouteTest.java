package io.github.darthbob.kawanav;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

import java.util.Arrays;
import java.util.List;

/** The same links as in the iOS port's GoogleRouteTests. */
public class GoogleRouteTest {

    private static String text(List<GoogleRoute.Stop> stops) {
        StringBuilder sb = new StringBuilder();
        for (GoogleRoute.Stop s : stops) {
            if (sb.length() > 0) sb.append(" | ");
            if (s.shaping) sb.append("~");
            if (s.isPosition()) sb.append("position");
            sb.append(s.name);
            if (s.at != null) sb.append("(").append(s.at[0]).append(" ").append(s.at[1]).append(")");
        }
        return sb.toString();
    }

    @Test
    public void aLongLinkHasNamesAndPlaces() {
        String l = "https://www.google.com/maps/dir/Bad+T%C3%B6lz/Sylvenstein%2FDamm,+Lenggries/Tegernsee/@47.6,11.5,11z/"
                + "data=!3m1!4b1!4m25!4m24!1m10!1m1!1s0x479d:0x41d!2m2!1d11.5567!2d47.7603!3m4!1m2!1d11.6!2d47.7!3s0x1:0x2"
                + "!1m5!1m1!1s0x479e:0x5!2m2!1d11.5461!2d47.5807!1m5!1m1!1s0x479f:0x6!2m2!1d11.756!2d47.71!3e0?entry=ttu";
        assertEquals("Bad Tölz(47.7603 11.5567) | ~(47.7 11.6) | Sylvenstein/Damm, Lenggries(47.5807 11.5461) | Tegernsee(47.71 11.756)",
                text(GoogleRoute.stops(l)));
    }

    @Test
    public void theRidersPositionAndPlainCoordinates() {
        assertEquals("position | (47.71 11.756)", text(GoogleRoute.stops("https://www.google.com/maps/dir//47.71,11.756/@47.6,11.5,11z")));
        assertEquals("(47.1 9.5) | (47.2 9.6)", text(GoogleRoute.stops("https://www.google.de/maps/dir/47.1,9.5/47.2,+9.6/")));
        assertEquals("position | Tegernsee(47.71 11.756)", text(GoogleRoute.stops("https://www.google.com/maps/dir/My+Location/Tegernsee/"
                + "data=!4m9!4m8!1m1!4e1!1m5!1m1!1s0x479f:0x6!2m2!1d11.756!2d47.71!3e0")));
        // names only: they are looked up
        assertEquals("Bad Tölz | Tegernsee", text(GoogleRoute.stops("https://www.google.com/maps/dir/Bad+T%C3%B6lz/Tegernsee/data=!4m2!4m1!3e0")));
    }

    @Test
    public void linksWithParameters() {
        assertEquals("(47.1 9.5) | (47.3 9.7) | Sankt Anton | Tegernsee", text(GoogleRoute.stops("https://www.google.com/maps/dir/?api=1"
                + "&origin=47.1%2C9.5&waypoints=47.3,9.7%7Cvia:Sankt+Anton&destination=Tegernsee&travelmode=driving")));
        assertEquals("position | Vaduz", text(GoogleRoute.stops("https://www.google.com/maps/dir/?api=1&destination=Vaduz")));
        assertEquals("(47.1 9.5) | Chur | (46.5 9.8)", text(GoogleRoute.stops("https://maps.google.com/maps?saddr=47.1,9.5&daddr=Chur+to:46.5,9.8&dirflg=d")));
        assertEquals("position | Vaduz", text(GoogleRoute.stops("https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Fmaps%2Fdir%2F%3Fapi%3D1%26destination%3DVaduz&gl=DE")));
    }

    @Test
    public void whatGooglesAppShares() {
        assertEquals("(47.1 9.5) | Chur, Schweiz(46.85 9.53) | St. Moritz, Via Maistra 12, Schweiz(46.5 -9.8)", text(GoogleRoute.stops(
                "https://maps.google.com/?geocode=FWCwzgIdYPWQAA%3D%3D;FdDfygIdkGqRACkBAgM%3D;FaCIxQIdwHZq_w%3D%3D&daddr=Chur,+Schweiz+to:St.+Moritz,+Via+Maistra+12,+Schweiz&saddr=47.1,9.5&dirflg=d&g_st=iw")));
    }

    @Test
    public void otherLinksAreNoRoutes() {
        assertNull(GoogleRoute.stops(null));
        assertNull(GoogleRoute.stops("https://maps.app.goo.gl/abc"));
        assertNull(GoogleRoute.stops("https://www.google.com/maps/place/Vaduz/@47.14,9.52,17z/data=!3d47.14!4d9.52"));
        assertNull(GoogleRoute.stops("https://example.com/maps/dir/47.1,9.5/47.2,9.6"));
        assertNull(GoogleRoute.stops("https://google.com.example.org/maps/dir/47.1,9.5/47.2,9.6"));
        assertNull(GoogleRoute.stops("https://www.google.com/maps/dir/47.1,9.5/"));
        assertNull(GoogleRoute.stops("geo:47.14,9.52"));
    }

    @Test
    public void pointsKeepGoogleOnTheRoute() {
        assertEquals(Arrays.asList(), GoogleRoute.between(Arrays.asList(), 9000));
        assertEquals(Arrays.asList(5000.0, 10_000.0, 15_000.0, 20_000.0, 29_000.0), GoogleRoute.between(Arrays.asList(20_000.0), 38_000));
        List<Double> many = GoogleRoute.between(Arrays.asList(70_000.0, 30_000.0), 200_000);
        assertEquals(GoogleRoute.MOST_BETWEEN, many.size());
        assertTrue(many.contains(70_000.0) && many.contains(30_000.0));
    }

    @Test
    public void aRoutesLinkIsReadBack() throws Exception {
        RouteGraph g = TestGraphs.open(TestGraphs.build(Arrays.asList(TestGraphs.way(new long[]{1, 2}, 0, 0, 24_000, 0))));
        Route r = new Router(g).route(new Router.Request(Arrays.asList(new double[]{TestGraphs.lat(0), TestGraphs.lon(0)},
                new double[]{TestGraphs.lat(0), TestGraphs.lon(8000)}, new double[]{TestGraphs.lat(0), TestGraphs.lon(24_000)}),
                RouteProfile.of(RouteProfile.Kind.FASTEST)));
        List<GoogleRoute.Stop> back = GoogleRoute.stops(GoogleRoute.link(r));
        assertEquals(4, back.size());
        assertArrayEquals(new double[]{TestGraphs.lat(0), TestGraphs.lon(8000)}, back.get(1).at, 1e-4);
        assertArrayEquals(new double[]{TestGraphs.lat(0), TestGraphs.lon(16_000)}, back.get(2).at, 1e-3);
    }
}
