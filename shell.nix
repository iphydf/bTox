# NixOS dev shell for bTox (Flutter 3.47 matching CI, Android SDK, and clang for
# ffigen). `--arg c-toxcore PATH` takes a local checkout.
{
  c-toxcore ? builtins.fetchGit {
    url = "https://github.com/TokTok/c-toxcore";
    rev = "844cd6156236b66ee65f0a3ecea46502b1d31474";
    submodules = true;
  },
}:
let
  # The Android SDK, NDK and toxcore are the ones all our Android apps use.
  android = import ((c-toxcore.outPath or c-toxcore) + "/other/android") { };
  inherit (android) pkgs;
in
android.shell {
  platformVersions = [ "34" "35" "36" ];
  buildToolsVersions = [ "35.0.0" ];
  packages = [ pkgs.flutter347 pkgs.clang pkgs.llvmPackages.libclang.lib ];
  env = {
    LIBCLANG_PATH = "${pkgs.llvmPackages.libclang.lib}/lib";
    ORG_GRADLE_PROJECT_debuggable = "1";
    # Needed by host `flutter test` to load sqlite.
    LD_LIBRARY_PATH = "${pkgs.sqlite.out}/lib";
  };
}
