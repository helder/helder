package helder.core.geom;

// A rectangle: its corner (x, y) and its size, in the units of what gives
// it (a window's pixels, a node's points). A structure: a frame's or a
// gesture's code that asks every move fills one it keeps (Node.rectInto)
@:typescript
typedef Rect = {x:Float, y:Float, width:Float, height:Float};
