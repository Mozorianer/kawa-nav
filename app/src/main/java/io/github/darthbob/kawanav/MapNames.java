package io.github.darthbob.kawanav;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Writes the names of the own map: towns, road numbers, petrol stations and the like with their sign. */
final class MapNames {

    private final Context context;
    private final float dp;
    private final boolean night;
    private final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG), halo = new Paint(Paint.ANTI_ALIAS_FLAG), fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Map<Integer, Drawable> signs = new HashMap<>();
    /** Where the frame's names are: none is written over another. */
    private final List<RectF> taken = new ArrayList<>();

    MapNames(Context context, boolean night) {
        this.context = context;
        this.night = night;
        dp = context.getResources().getDisplayMetrics().density;
        text.setTextAlign(Paint.Align.CENTER);
        halo.setTextAlign(Paint.Align.CENTER);
        halo.setStyle(Paint.Style.STROKE);
        halo.setStrokeJoin(Paint.Join.ROUND);
        halo.setStrokeWidth(dp * 3);
        halo.setColor(night ? 0xD0000000 : 0xE0FFFFFF);
    }

    /** A new frame. */
    void begin() {
        taken.clear();
    }

    void draw(Canvas canvas, MapPlace p, float x, float y) {
        boolean number = p.kind == MapPlace.ROAD_NUMBER, town = MapPlace.settlement(p.kind);
        float size = number ? 11 : p.kind == MapPlace.CITY ? 18 : p.kind == MapPlace.TOWN ? 15 : p.kind == MapPlace.VILLAGE ? 13 : 12;
        // a petrol station's sign says enough
        String name = p.kind == MapPlace.FUEL ? "" : p.name.length() > 26 ? p.name.substring(0, 25) + "…" : p.name;
        Typeface face = town || number ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT;
        for (Paint t : new Paint[]{text, halo}) {
            t.setTextSize(size * dp);
            t.setTypeface(face);
        }
        text.setColor(night ? 0xFFFFFFFF : 0xFF171717);
        float sign = town || number ? 0 : 20 * dp, line = name.isEmpty() ? 0 : text.descent() - text.ascent();
        float w = Math.max(name.isEmpty() ? 0 : text.measureText(name) + (number ? 10 : 6) * dp, sign), h = sign + line + (number ? 3 * dp : 0);
        RectF box = new RectF(x - w / 2, y - h / 2, x + w / 2, y + h / 2);
        for (RectF t : taken) if (RectF.intersects(t, box)) return;
        taken.add(box);
        if (number) {
            fill.setStyle(Paint.Style.FILL);
            fill.setColor(night ? 0xFF232826 : 0xFFFFFFFF);
            canvas.drawRoundRect(box, 4 * dp, 4 * dp, fill);
            fill.setStyle(Paint.Style.STROKE);
            fill.setStrokeWidth(dp);
            fill.setColor(night ? 0xFF6E7A73 : 0xFF8A948E);
            canvas.drawRoundRect(box, 4 * dp, 4 * dp, fill);
            canvas.drawText(name, x, y - (text.ascent() + text.descent()) / 2, text);
            return;
        }
        if (sign > 0) {
            float cy = box.top + sign / 2;
            fill.setStyle(Paint.Style.FILL);
            fill.setColor(0xFFFFFFFF);
            canvas.drawCircle(x, cy, sign / 2, fill);
            fill.setColor(MapKinds.colour(p.kind));
            canvas.drawCircle(x, cy, sign / 2 - 1.2f * dp, fill);
            Drawable d = signs.computeIfAbsent(p.kind, k -> {
                Drawable i = context.getDrawable(MapKinds.icon(k)).mutate();
                i.setTint(0xFFFFFFFF);
                return i;
            });
            int r = Math.round(6.2f * dp);
            d.setBounds(Math.round(x) - r, Math.round(cy) - r, Math.round(x) + r, Math.round(cy) + r);
            d.draw(canvas);
        }
        if (name.isEmpty()) return;
        float base = box.top + sign - text.ascent();
        canvas.drawText(name, x, base, halo);
        canvas.drawText(name, x, base, text);
    }
}
