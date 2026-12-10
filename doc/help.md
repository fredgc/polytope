# Polytope

The word "polytope" means the generalization of a polygon or polyhedron in
multiple dimensions. We can talk about the "cells" of a polytope, which are
the generalization of sides or faces.
Each cell of an n-polytope is an (n-1)-polytope.

This program only looks at regular convex polytopes. That means all of the
cells and angles are the same. In 3 dimensions, the five regular polytopes are
called the Platonic Solids.

## Types

### Simplex

A simplex is the smallest polytope. A line segment, a triangle, and a
tetrahedron are simplexes. In higher dimensions, an n-simplex is created by
taking an (n-1)-simplex and adding a new vertex above it connected to all
existing vertices. There is a simplex in every dimension.

### Hypercube

A hypercube (or n-cube) is the generalization of a square or cube. There is a
hypercube in every dimension.

### Cross Type (Orthoplex)

An n-dimensional cross-polytope is made by taking an (n-1)-dimensional cube
and adding one point above and one point below, connecting each vertex to both
new points. There is a cross-polytope in every dimension.
In three dimension, the cross type polytope is an octahedron.

### Dodecahedron

The dodecahedron exists only in 3 dimensions and has 12 pentagonal faces.

### Icosahedron

The icosahedron exists only in 3 dimensions and has 20 triangular faces.

### 24-Cell

The 24-cell exists only in 4 dimensions and has 24 octahedral cells.

### 120-Cell

The 120-cell exists only in 4 dimensions and has 120 dodecahedral cells, 600
vertices, and 1,200 edges. It is the 4-dimensional analogue of the dodecahedron
and the dual of the 600-cell.

### 600-Cell

The 600-cell exists only in 4 dimensions and has 600 tetrahedral cells, 120
vertices, and 720 edges. It is the 4-dimensional analogue of the icosahedron
and the dual of the 120-cell.
