package io.github.darthbob.kawanav;

import android.app.AlertDialog;
import android.os.Handler;
import android.os.Looper;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.function.Consumer;

/** "Nearby": petrol, food and the like around a place, from the downloaded regions; nothing goes online. */
final class NearbyDialog {
    private NearbyDialog() {}

    /** Looked for within so many metres, further out only when there is little. */
    private static final double NEAR_M = 15_000, FAR_M = 50_000;
    private static final int MOST = 25;

    /** Asks what the rider looks for, then which one; {@code chosen} gets it. */
    static void show(KawaActivity a, double lat, double lon, Consumer<Places.Place> chosen) {
        LinearLayout list = a.column();
        list.setPadding(a.dp(Ui.SPACE4), a.dp(Ui.SPACE2), a.dp(Ui.SPACE4), 0);
        AlertDialog d = dialog(a, Lang.t(R.string.nearby_title), list);
        for (int kind : MapKinds.AROUND) {
            list.addView(a.listRow(MapKinds.icon(kind), MapKinds.name(kind), null, null, true, v -> {
                d.dismiss();
                find(a, kind, lat, lon, chosen);
            }));
        }
        d.show();
    }

    private static AlertDialog dialog(KawaActivity a, String title, LinearLayout content) {
        ScrollView scroll = new ScrollView(a);
        scroll.addView(content);
        return new AlertDialog.Builder(a).setTitle(title).setView(scroll)
                .setNegativeButton(Lang.t(R.string.common_cancel), null).create();
    }

    private static void find(KawaActivity a, int kind, double lat, double lon, Consumer<Places.Place> chosen) {
        LinearLayout list = a.column();
        list.setPadding(a.dp(Ui.SPACE4), a.dp(Ui.SPACE2), a.dp(Ui.SPACE4), 0);
        TextView info = a.secondary(Lang.t(R.string.planner_searching));
        list.addView(info);
        AlertDialog d = dialog(a, MapKinds.name(kind), list);
        d.show();
        boolean imperial = Hub.prefs(a).getBoolean(Hub.KEY_IMPERIAL, false);
        android.content.Context app = a.getApplicationContext();
        new Thread(() -> {
            List<MapSearch.Near> found = new ArrayList<>();
            boolean old = false;
            try {
                MapPainter map = RoutingData.map(app);
                old = RoutingData.oldMaps();
                found = MapSearch.around(lat, lon, Set.of(kind), NEAR_M, map.sheets, MOST);
                if (found.size() < 5) found = MapSearch.around(lat, lon, Set.of(kind), FAR_M, map.sheets, MOST);
            } catch (Exception e) {
                Logger.log("Nearby: " + e);
            }
            List<MapSearch.Near> l = found;
            boolean update = old;
            new Handler(Looper.getMainLooper()).post(() -> {
                if (!d.isShowing()) return;
                info.setVisibility(l.isEmpty() ? android.view.View.VISIBLE : android.view.View.GONE);
                info.setText(Lang.t(update ? R.string.planner_search_update : R.string.nearby_none));
                for (MapSearch.Near n : l) {
                    String label = MapKinds.label(n.place);
                    list.addView(a.listRow(MapKinds.icon(kind), n.place.name.isEmpty() ? MapKinds.name(kind) : n.place.name,
                            n.place.detail.isEmpty() ? null : n.place.detail, NavText.shown(n.metres, imperial), false, v -> {
                                d.dismiss();
                                chosen.accept(new Places.Place(label, n.place.lat, n.place.lon));
                            }));
                }
            });
        }, "nearby").start();
    }
}
