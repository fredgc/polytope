# Keep JNI callback methods on PolytopeXrBridge from being stripped/renamed by R8.
-keep class org.gchouse.polytope.PolytopeXrBridge {
    *;
}
