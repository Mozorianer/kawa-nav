package io.github.darthbob.kawanav;

/** How the kinds of places of the offline map look and are called. */
final class MapKinds {
    private MapKinds() {}

    /** What can be looked for around the rider. */
    static final int[] AROUND = {MapPlace.FUEL, MapPlace.FOOD, MapPlace.CAFE, MapPlace.VIEWPOINT, MapPlace.STAY,
            MapPlace.CAMPING, MapPlace.WORKSHOP, MapPlace.HOSPITAL, MapPlace.PHARMACY, MapPlace.TOILETS};

    static int icon(int kind) {
        switch (kind) {
            case MapPlace.STREET: case MapPlace.ROAD_NUMBER: return R.drawable.ic_road;
            case MapPlace.PEAK: return R.drawable.ic_peak;
            case MapPlace.PASS: return R.drawable.ic_pass;
            case MapPlace.FUEL: return R.drawable.ic_fuel;
            case MapPlace.FOOD: return R.drawable.ic_food;
            case MapPlace.CAFE: return R.drawable.ic_cafe;
            case MapPlace.STAY: return R.drawable.ic_hotel;
            case MapPlace.CAMPING: return R.drawable.ic_camping;
            case MapPlace.VIEWPOINT: return R.drawable.ic_view;
            case MapPlace.SIGHT: return R.drawable.ic_camera;
            case MapPlace.HOSPITAL: return R.drawable.ic_hospital;
            case MapPlace.PHARMACY: return R.drawable.ic_pharmacy;
            case MapPlace.TOILETS: return R.drawable.ic_toilets;
            case MapPlace.WORKSHOP: return R.drawable.ic_workshop;
            case MapPlace.STATION: return R.drawable.ic_train;
            default: return R.drawable.ic_pin;
        }
    }

    static int colour(int kind) {
        switch (kind) {
            case MapPlace.FUEL: return 0xFF1F6FD1;
            case MapPlace.HOSPITAL: case MapPlace.PHARMACY: return 0xFFC62828;
            case MapPlace.PEAK: return 0xFF7A5A3A;
            case MapPlace.PASS: case MapPlace.VIEWPOINT: case MapPlace.CAMPING: return 0xFF2F7A12;
            case MapPlace.FOOD: case MapPlace.CAFE: return 0xFFB35A00;
            default: return 0xFF5B6660;
        }
    }

    /** What the kind is called; "" for towns and streets, whose names say it. */
    static String name(int kind) {
        switch (kind) {
            case MapPlace.PEAK: return Lang.t(R.string.kind_peak);
            case MapPlace.PASS: return Lang.t(R.string.kind_pass);
            case MapPlace.FUEL: return Lang.t(R.string.kind_fuel);
            case MapPlace.FOOD: return Lang.t(R.string.kind_food);
            case MapPlace.CAFE: return Lang.t(R.string.kind_cafe);
            case MapPlace.STAY: return Lang.t(R.string.kind_stay);
            case MapPlace.CAMPING: return Lang.t(R.string.kind_camping);
            case MapPlace.VIEWPOINT: return Lang.t(R.string.kind_viewpoint);
            case MapPlace.SIGHT: return Lang.t(R.string.kind_sight);
            case MapPlace.HOSPITAL: return Lang.t(R.string.kind_hospital);
            case MapPlace.PHARMACY: return Lang.t(R.string.kind_pharmacy);
            case MapPlace.TOILETS: return Lang.t(R.string.kind_toilets);
            case MapPlace.WORKSHOP: return Lang.t(R.string.kind_workshop);
            case MapPlace.STATION: return Lang.t(R.string.kind_station);
            default: return "";
        }
    }

    /** "Aral, Bad Tölz"; one without a name by its kind: "Petrol station, Bad Tölz". */
    static String label(MapPlace p) {
        String name = p.name.isEmpty() ? name(p.kind) : p.name;
        return p.detail.isEmpty() ? name : name + ", " + p.detail;
    }
}
