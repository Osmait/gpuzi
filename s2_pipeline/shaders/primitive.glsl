// KIND is 0 for rectangles, 1 for glyphs, and undefined when each instance says its own.
#ifdef KIND
#define IS_GLYPH (KIND == 1)
#else
#define DYNAMIC
#define IS_GLYPH (kind == 1)
#endif
