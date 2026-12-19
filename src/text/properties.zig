//! What Unicode says about one character, as the rules of this layer need it.
//!
//! `tools/unicode_tables.zig` fills these in from the files of Unicode. It looks for each value by
//! its name there, without the underscores, so a value that is missing here stops the tool.

/// Bidi_Class, for `bidi.zig`.
pub const BidiClass = enum(u5) {
    l,
    r,
    al,
    en,
    es,
    et,
    an,
    cs,
    nsm,
    bn,
    b,
    s,
    ws,
    on,
    lre,
    lro,
    rle,
    rlo,
    pdf,
    lri,
    rli,
    fsi,
    pdi,
};

/// Line_Break after rule LB1 of UAX #14, so `ai`, `cj`, `sa`, `sg` and `xx` do not appear.
pub const LineClass = enum(u6) {
    ak,
    al,
    ap,
    as,
    b2,
    ba,
    bb,
    bk,
    cb,
    cl,
    cm,
    cp,
    cr,
    eb,
    em,
    ex,
    gl,
    h2,
    h3,
    hh,
    hl,
    hy,
    id,
    in,
    is,
    jl,
    jt,
    jv,
    lf,
    nl,
    ns,
    nu,
    op,
    po,
    pr,
    qu,
    ri,
    sp,
    sy,
    vf,
    vi,
    wj,
    zw,
    zwj,
};

/// Grapheme_Cluster_Break of UAX #29.
pub const GraphemeClass = enum(u4) {
    other,
    cr,
    lf,
    control,
    extend,
    zwj,
    regional_indicator,
    prepend,
    spacing_mark,
    l,
    v,
    t,
    lv,
    lvt,
};

/// Word_Break of UAX #29.
pub const WordClass = enum(u5) {
    other,
    cr,
    lf,
    newline,
    extend,
    zwj,
    regional_indicator,
    format,
    katakana,
    hebrew_letter,
    a_letter,
    single_quote,
    double_quote,
    mid_num_let,
    mid_letter,
    mid_num,
    numeric,
    extend_num_let,
    w_seg_space,
};

/// Indic_Conjunct_Break: what joins the consonants of one syllable.
pub const Conjunct = enum(u2) { none, consonant, extend, linker };

pub const Bracket = enum(u2) { none, open, close };

/// Everything in one word, so that a character is looked up once.
pub const Properties = packed struct(u64) {
    bidi: BidiClass,
    line: LineClass,
    grapheme: GraphemeClass,
    word: WordClass,
    conjunct: Conjunct,
    /// Bidi_Paired_Bracket_Type.
    bracket: Bracket,
    /// The number of a `Script` in the tables.
    script: u8,
    /// Which set of the tables has all its scripts. 0 when `script` is the only one.
    script_set: u8,
    /// East_Asian_Width is Fullwidth, Wide or Halfwidth.
    east_asian: bool,
    /// General_Category is Pi, such as an opening quotation mark.
    initial_quote: bool,
    /// General_Category is Pf.
    final_quote: bool,
    /// General_Category is Mn, Mc or Me.
    mark: bool,
    /// Extended_Pictographic.
    pictograph: bool,
    /// Extended_Pictographic, and no character was assigned yet.
    pictograph_reserved: bool,
    emoji: bool,
    emoji_presentation: bool,
    emoji_modifier: bool,
    emoji_modifier_base: bool,
    _: u14 = 0,
};

/// How a code is split to look it up: the top bits give a block of the middle table, the next
/// ones a block of the bottom table, and the last ones a place in it.
pub const bottom_bits = 4;
pub const middle_bits = 5;

pub const codes_count = 0x110000;
