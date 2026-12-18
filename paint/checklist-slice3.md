# Paint slice 3 — greys and fill

1. Pen popover: pick each grey, draw a line. Expect: line shows black while drawing, turns the chosen grey about a third of a second after lifting.
2. Fill tool: draw a closed box and a circle, tap inside each. Expect: fills to the edge, no white halo, no leak outside.
3. Tap a filled area again with another fill grey. Expect: the whole area changes, nothing outside it.
4. Tap outside all shapes. Expect: the whole background fills.
5. Undo, then redo, after a fill. Expect: the fill disappears and comes back.
6. Draw a shape with a small gap, fill inside. Expect: it leaks out through the gap (that is correct).
