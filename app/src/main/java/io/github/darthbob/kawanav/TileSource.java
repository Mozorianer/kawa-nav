package io.github.darthbob.kawanav;

import android.graphics.Bitmap;

import java.util.Set;

/** The pictures a map is put together from, see {@link MapTiles} for how they are numbered. */
interface TileSource {
    /** The tile if it is there; otherwise null, and it is made and announced. */
    Bitmap get(int z, int x, int y);

    /** The tile if it is there, without making it. */
    Bitmap peek(int z, int x, int y);

    /** The tiles of the frame about to be drawn ({@link MapTiles#key}); no other is worth making. */
    void frame(Set<String> keys);

    void close();
}
