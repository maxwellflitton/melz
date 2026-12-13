# Added to the R8 rules of every app that uses the library. The native library
# finds these by name.
-keep class io.github.maxwellflitton.comb.Native {
    native <methods>;
    void fail(int, byte[], byte[]);
}
