# Polytope

Le mot « polytope » désigne la généralisation d'un polygone ou d'un polyèdre à
un nombre quelconque de dimensions. Nous parlons des « cellules » d'un
polytope, qui généralisent la notion de côtés ou de faces. Chaque cellule d'un
n-polytope est un (n-1)-polytope.

Ce programme étudie uniquement les polytopes convexes réguliers. Cela signifie
que toutes les cellules et tous les angles sont identiques. En 3 dimensions,
les cinq polytopes réguliers sont appelés solides de Platon.

## Types

### Simplexe

Un simplexe est le plus petit des polytopes. Un segment, un triangle et un
tétraèdre sont des simplexes. En dimension supérieure, un n-simplexe est
obtenu en prenant un (n-1)-simplexe et en ajoutant un nouveau sommet
au-dessus, relié à tous les sommets existants. Il existe un simplexe dans
chaque dimension.

### Hypercube

Un hypercube (ou n-cube) est la généralisation d'un carré ou d'un cube. Il
existe un hypercube dans chaque dimension.

### Polytope croisé (Orthoplexe)

Un orthoplexe à n dimensions est construit à partir d'un cube à (n-1)
dimensions en ajoutant un point au-dessus et un point au-dessous, et en
reliant chaque sommet à ces deux nouveaux points. Il existe un orthoplexe dans
chaque dimension. En trois dimensions, l'orthoplexe est un octaèdre.

### Dodécaèdre

Le dodécaèdre n'existe qu'en 3 dimensions et possède 12 faces pentagonales.

### Icosaèdre

L'icosaèdre n'existe qu'en 3 dimensions et possède 20 faces triangulaires.

### 24-cellules

Le 24-cellules n'existe qu'en 4 dimensions et possède 24 cellules
octaédriques.

### 120-cellules

Le 120-cellules n'existe qu'en 4 dimensions et possède 120 cellules
dodécaédriques, 600 sommets et 1 200 arêtes. Il est l'analogue en 4 dimensions
du dodécaèdre et le dual du 600-cellules.

### 600-cellules

Le 600-cellules n'existe qu'en 4 dimensions et possède 600 cellules
tétraédriques, 120 sommets et 720 arêtes. Il est l'analogue en 4 dimensions de
l'icosaèdre et le dual du 120-cellules.
