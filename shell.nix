# NixOS dev shell for bTox (Flutter 3.47 matching CI, Android SDK, and clang for
# ffigen). `--arg c-toxcore PATH` takes a local checkout.
{
  c-toxcore ? builtins.fetchGit {
    # TODO(iphydf): Set to TokTok once things are merged.
    url = "https://github.com/iphydf/c-toxcore";
    ref = "refs/heads/api-0.3";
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
  buildToolsVersions = [ "36.0.0" ];
  packages = [ pkgs.flutter347 pkgs.clang pkgs.llvmPackages.libclang.lib ];
  env = {
    LIBCLANG_PATH = "${pkgs.llvmPackages.libclang.lib}/lib";
    FLUTTER_ROOT = "${pkgs.flutter347}";
    ORG_GRADLE_PROJECT_debuggable = "1";
  };
}
