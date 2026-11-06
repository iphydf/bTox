# bTox on NixOS: Flutter 3.47 as CI has it, the Android SDK, and clang for ffigen.
let
  nixpkgs = builtins.fetchTarball {
    url = "https://github.com/NixOS/nixpkgs/archive/9fbb54b33e91ee4ca368e35a78e0613c720600b3.tar.gz";
    sha256 = "sha256:0q7588a893rijgzwpcba5q72cjzmha4pgi6aaghipp2aj8872pki";
  };
  pkgs = import nixpkgs {
    system = "x86_64-linux";
    config = {
      allowUnfree = true;
      android_sdk.accept_license = true;
    };
  };
  android = pkgs.androidenv.composeAndroidPackages {
    platformVersions = [ "34" "35" "36" ];
    buildToolsVersions = [ "35.0.0" ];
    includeNDK = true;
    ndkVersions = [ "27.0.12077973" ];
  };
  sdk = "${android.androidsdk}/libexec/android-sdk";
in
pkgs.mkShell {
  packages = [ pkgs.flutter347 android.androidsdk pkgs.jdk17 pkgs.clang pkgs.llvmPackages.libclang.lib ];
  LIBCLANG_PATH = "${pkgs.llvmPackages.libclang.lib}/lib";
  ANDROID_HOME = sdk;
  ANDROID_SDK_ROOT = sdk;
  JAVA_HOME = pkgs.jdk17.home;
  ORG_GRADLE_PROJECT_debuggable = "1";
  # The host's `flutter test` opens sqlite.
  LD_LIBRARY_PATH = "${pkgs.sqlite.out}/lib";
  # Gradle's own aapt2 is a generic Linux binary that NixOS can't run.
  GRADLE_OPTS = "-Dorg.gradle.project.android.aapt2FromMavenOverride=${sdk}/build-tools/35.0.0/aapt2";
}
