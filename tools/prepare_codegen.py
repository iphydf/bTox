#!/usr/bin/env python3
"""Offline codegen step for bTox inside Bazel (ffigen + freezed/drift/riverpod build_runner)."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess


def main() -> None:
    toxcore_dir = Path("packages/toxcore")
    libclang = os.environ.get("LIBCLANG_PATH")
    if libclang:
        pubspec = toxcore_dir / "pubspec.yaml"
        text = pubspec.read_text(encoding="utf-8")
        if "llvm-path:" not in text:
            llvm_root = str(Path(libclang).resolve().parent)
            pubspec.write_text(f"{text}\n  llvm-path:\n    - \"{llvm_root}\"\n", encoding="utf-8")
    subprocess.check_call(["dart", "pub", "get", "--offline"], cwd=toxcore_dir)
    subprocess.check_call(["dart", "run", "ffigen"], cwd=toxcore_dir)

    ffi_dart = (toxcore_dir / "lib/ffi/generated/toxcore.ffi.dart").read_text(encoding="utf-8")
    js_dart = (
        ffi_dart.replace("dart:ffi", "package:wasm_ffi/ffi.dart")
        .replace(
            "ignore_for_file: type=lint",
            "ignore_for_file: type=lint, subtype_of_sealed_class",
        )
        .replace("ffi.Bool", "ffi.Int8")
        .replace("ffi.Char", "ffi.Int8")
        .replace("ffi.Size", "ffi.Uint32")
        .replace("ffi.UnsignedInt", "ffi.Uint32")
    )
    (toxcore_dir / "lib/ffi/generated/toxcore.js.dart").write_text(js_dart, encoding="utf-8")

    subprocess.check_call(
        ["dart", "run", "build_runner", "build", "--delete-conflicting-outputs"],
        cwd=toxcore_dir,
    )
    subprocess.check_call(
        ["dart", "run", "build_runner", "build", "--delete-conflicting-outputs"],
    )
    subprocess.check_call(["dart", "run", "drift_dev", "make-migrations"])


if __name__ == "__main__":
    main()
