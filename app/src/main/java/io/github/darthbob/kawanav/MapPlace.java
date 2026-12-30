package io.github.darthbob.kawanav;

/** A place of the offline map: a town, a street, a pass, somewhere to eat. */
public final class MapPlace {

    // the kinds, as they are stored: the more important ones first
    static final int CITY = 1, TOWN = 2, VILLAGE = 3, SUBURB = 4, HAMLET = 5, STREET = 6, PEAK = 7, PASS = 8,
            FUEL = 9, FOOD = 10, CAFE = 11, STAY = 12, CAMPING = 13, VIEWPOINT = 14, SIGHT = 15, HOSPITAL = 16,
            PHARMACY = 17, TOILETS = 18, WORKSHOP = 19, STATION = 20,
            /** The number of a road, for the map only. */
            ROAD_NUMBER = 21;

    public final int kind;
    /** Empty for one that has none: a petrol station, a viewpoint. */
    public final String name;
    /** The town of a street or a café, the height of a pass. */
    public final String detail;
    public final double lat, lon;

    MapPlace(int kind, String name, String detail, double lat, double lon) {
        this.kind = kind;
        this.name = name;
        this.detail = detail;
        this.lat = lat;
        this.lon = lon;
    }

    static boolean settlement(int kind) {
        return kind <= HAMLET;
    }

    /** How large the map writes the name, in dp. */
    static int textSize(int kind) {
        return kind == CITY ? 16 : kind == TOWN ? 13 : kind == VILLAGE ? 12 : 11;
    }
}
