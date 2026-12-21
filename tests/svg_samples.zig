//! Drawings that use everything that `scene.svg` reads. The reference images show them, and the
//! check of damaged files starts from them.

pub const Sample = struct { name: []const u8, bytes: []const u8 };

pub const all = [_]Sample{
    .{ .name = "shapes", .bytes = shapes },
    .{ .name = "outlines", .bytes = outlines },
    .{ .name = "lines", .bytes = lines },
    .{ .name = "dashes", .bytes = dashes },
    .{ .name = "linear", .bytes = linear },
    .{ .name = "radial", .bytes = radial },
    .{ .name = "groups", .bytes = groups },
    .{ .name = "styles", .bytes = styles },
};

/// Every shape with a name, and a box that is wider than its place.
const shapes =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 -4 96 88">
    \\  <title>Shapes</title>
    \\  <rect x="2" y="2" width="28" height="20" fill="#e64"/>
    \\  <rect x="34" y="2" width="28" height="20" rx="8" fill="#4a6" stroke="#021"
    \\    stroke-width="2"/>
    \\  <rect x="66" y="2" width="28" height="20" rx="4" ry="40" fill="#46e"/>
    \\  <circle cx="16" cy="40" r="13" fill="gold"/>
    \\  <ellipse cx="48" cy="40" rx="14" ry="8" fill="hsl(300,60%,60%)"
    \\    transform="rotate(30 48 40)"/>
    \\  <polygon points="80,28 93,52 67,52" fill="none" stroke="crimson" stroke-width="3"/>
    \\  <polyline points="4 60 14 76 24 60 34 76 44 60" fill="none" stroke="#fff" stroke-width="3"/>
    \\  <line x1="52" y1="76" x2="92" y2="60" stroke="rgb(120 220 255 / 80%)" stroke-width="5"/>
    \\</svg>
;

/// Every letter of an outline, both rules of what is inside, and one that ends in a mistake.
const outlines =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 96 96">
    \\  <path fill="#fc6" d="M4 4h24v12H16V28H4z"/>
    \\  <path fill="#6cf" d="m36 4c0 16 24-8 24 8s-24 0-24 16S60 20 60 28"/>
    \\  <path fill="none" stroke="#c6f" stroke-width="3" d="M68 28q6-32 12-12t12-12"/>
    \\  <path fill="#6f9" d="M24 52L14 36A12 12 0 1024 52zM32 36a14 8 20 0122 12A14 8 20 1132 36"/>
    \\  <path fill="#f69" fill-rule="evenodd" d="M80 34l9 27-23-17h28L71 61z"/>
    \\  <path fill="#f69" d="M16 66l9 27L2 76h28L7 93z"/>
    \\  <path fill="#ddd" fill-rule="evenodd" d="M36 66h26v26H36zM38 68v22h22V68zM42 72h14v14H42z"/>
    \\  <path fill="#9ab" d="M70 68h22v22H70z l5"/>
    \\</svg>
;

const lines =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 96 96">
    \\  <g fill="none" stroke="#8cf" stroke-width="8">
    \\    <path d="M8 26L20 8l12 18"/>
    \\    <path d="M40 26L52 8l12 18" stroke-linejoin="round" stroke-linecap="round"/>
    \\    <path d="M72 26L84 8l8 18" stroke-linejoin="bevel" stroke-linecap="square"/>
    \\    <path d="M8 56l24-4-24-4" stroke-miterlimit="20" stroke-width="3"/>
    \\    <path d="M44 40h16v16H44z" stroke-linejoin="miter" stroke="#fa8"/>
    \\    <path d="M72 40c0 24 20 24 20 0" stroke-width="5" stroke-linecap="round"/>
    \\    <path d="M14 76h0" stroke-linecap="round" stroke-width="16"/>
    \\    <path d="M40 76z" stroke-linecap="square" stroke-width="12"/>
    \\    <circle r="4" transform="translate(74 76) scale(4 2)" stroke-width="2" stroke="#8f8"/>
    \\  </g>
    \\</svg>
;

const dashes =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 96 96">
    \\  <g fill="none" stroke="#fd8" stroke-width="4">
    \\    <path d="M4 8h88" stroke-dasharray="12 6"/>
    \\    <path d="M4 18h88" stroke-dasharray="12,6,2"/>
    \\    <path d="M4 28h88" stroke-dasharray="0 8" stroke-linecap="round" stroke-width="5"/>
    \\    <path d="M4 38h88" stroke-dasharray="10" stroke-dashoffset="-5" stroke-linecap="square"/>
    \\    <path d="M8 50h34v38H8z" stroke-dasharray="9 5" stroke="#8df"/>
    \\    <circle cx="70" cy="69" r="19" stroke-dasharray="5% 4" stroke="#f8d"/>
    \\  </g>
    \\</svg>
;

const linear =
    \\<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
    \\     width="48" height="48" viewBox="0 0 96 96">
    \\  <defs>
    \\    <linearGradient id="a"><stop stop-color="#f40"/><stop offset=".5" stop-color="#fd0"/>
    \\      <stop offset="100%" stop-color="#08f" stop-opacity=".3"/></linearGradient>
    \\    <linearGradient id="b" xlink:href="#a" x2="0" y2="1"/>
    \\    <linearGradient id="c" href="#a" gradientUnits="userSpaceOnUse" x1="4" x2="20"
    \\      y1="60" y2="68" spreadMethod="reflect"/>
    \\    <linearGradient id="d" href="#c" spreadMethod="repeat"
    \\      gradientTransform="rotate(45 60 60)"/>
    \\    <linearGradient id="e"><stop stop-color="#0c8"/></linearGradient>
    \\    <linearGradient id="f"/>
    \\  </defs>
    \\  <rect x="4" y="4" width="40" height="24" fill="url(#a)"/>
    \\  <circle cx="72" cy="22" r="18" fill="url(#b)"/>
    \\  <rect x="4" y="50" width="40" height="40" fill="url(#c)" fill-opacity=".8"/>
    \\  <rect x="52" y="50" width="40" height="22" fill="url('#d')"/>
    \\  <rect x="52" y="76" width="16" height="14" fill="url(#e)"/>
    \\  <rect x="72" y="76" width="20" height="14" fill="url(#f)" stroke="url(#gone) #fff"/>
    \\  <path d="M4 38h88" stroke="url(#a)" stroke-width="5"/>
    \\  <path d="M4 44c30 5 60-5 88 0" stroke="url(#a)" stroke-width="3" fill="none"/>
    \\</svg>
;

const radial =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 96 96">
    \\  <radialGradient id="a"><stop stop-color="#fff"/><stop offset=".4" stop-color="#fa0"/>
    \\    <stop offset=".4" stop-color="#a05"/><stop offset="1" stop-color="#205"/></radialGradient>
    \\  <radialGradient id="b" href="#a" fx=".25" fy=".3"/>
    \\  <radialGradient id="c" href="#a" r=".2" spreadMethod="repeat"/>
    \\  <radialGradient id="d" href="#a" gradientUnits="userSpaceOnUse" cx="70" cy="70"
    \\    r="24" fr="8" gradientTransform="translate(0 35) scale(1 .5)"/>
    \\  <rect x="4" y="4" width="40" height="40" fill="url(#a)"/>
    \\  <circle cx="72" cy="24" r="20" fill="url(#b)"/>
    \\  <rect x="4" y="52" width="40" height="40" fill="url(#c)"/>
    \\  <rect x="48" y="52" width="44" height="40" fill="url(#d)"/>
    \\</svg>
;

/// Opacity of what is one on top of another, clips, clips inside clips, and what is used again.
const groups =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 96 96">
    \\  <defs>
    \\    <g id="pair"><circle cx="14" cy="14" r="10" fill="#f55"/>
    \\      <circle cx="24" cy="20" r="10" fill="#5af"/></g>
    \\    <clipPath id="star"><path clip-rule="evenodd" d="M24 4l12 38L4 18h40L12 42z"/></clipPath>
    \\    <clipPath id="two" transform="translate(48 48)"><rect x="4" y="4" width="22" height="22"/>
    \\      <use href="#dot"/></clipPath>
    \\    <circle id="dot" cx="30" cy="30" r="12"/>
    \\  </defs>
    \\  <use href="#pair" opacity=".5"/>
    \\  <g opacity=".5" transform="translate(48)"><use href="#pair" y="4"/>
    \\    <g opacity=".5"><rect x="26" y="4" width="18" height="34" fill="#fff"/></g></g>
    \\  <g transform="translate(0 48)" clip-path="url(#star)">
    \\    <rect width="48" height="24" fill="#fc0"/>
    \\    <rect y="24" width="48" height="24" fill="#0cf"/></g>
    \\  <g clip-path="url(#two)"><rect x="48" y="48" width="48" height="48" fill="#9f6"
    \\    stroke="#000" stroke-width="16" clip-path="url(#gone)"/></g>
    \\  <use href="#nothing"/><g display="none"><text>never seen</text></g>
    \\</svg>
;

/// A style sheet, inherited colors, and tags of other programs in between.
const styles =
    \\<?xml version="1.0"?><!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "svg11.dtd" [
    \\  <!ENTITY space "http://www.w3.org/2000/svg"> ]>
    \\<svg:svg xmlns:svg="&space;" xmlns:tool="urn:tool" viewBox="0 0 96 96" width="48">
    \\  <svg:style type="text/css"><![CDATA[
    \\    /* <not a tag */ .text { color: #8cf } .line, #one { stroke: #fff; stroke-width: 4 }
    \\    rect { fill: #a4f } rect.soft { fill-opacity: 50% } @media print { rect { fill: red } }
    \\  ]]></svg:style>
    \\  <tool:view zoom="4"><tool:guide/></tool:view>
    \\  <svg:g class="text" fill="currentColor">
    \\    <svg:circle cx="20" cy="20" r="14"/>
    \\    <svg:circle cx="54" cy="20" r="14" style="color: tomato; fill: currentColor !important"/>
    \\    <svg:rect class="soft line" x="8" y="48" width="36" height="36" fill="lime"/>
    \\    <svg:rect id="one" x="54" y="48" width="32" height="36"
    \\      style="fill:none;paint-order:stroke"/>
    \\    <svg:path d="M76&#10;8h12v26H76z" visibility="hidden"/>
    \\  </svg:g>
    \\</svg:svg>
;
