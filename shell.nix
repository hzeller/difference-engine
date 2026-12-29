{ pkgs ? import <nixpkgs> {} }:
let
  used_stdenv = pkgs.stdenv;
  #  used_stdenv = pkgs.clangStdenv;
  xls = pkgs.stdenv.mkDerivation rec {
    name = "xls";
    version = "v0.0.0-11397-gbc97c02c1";
    src = pkgs.fetchurl {
      url = "https://github.com/google/xls/releases/download/${version}/xls-${version}-linux-x64.tar.gz";
      hash = "sha256-9YvtYq7GCsGnkpEVeICY1W6+dPyQyi/5FXx0BrdyUsE=";
    };
    nativeBuildInputs = [ pkgs.makeWrapper ];
    installPhase = ''
        mkdir -p $out/bin

        # The XLS names are very non-descript, and use underscores.
        # Give them some proper names.
        for f in *_main ; do
           mv $f $out/bin/$(echo xls-$f | sed 's/_main//' | sed 's/_/-/g');
        done

        # dslx binaries don't have the main-suffix anymore, but still
        # punchcard-era underscores.
        mv dslx_ls $out/bin/dslx-ls
        mv dslx_fmt $out/bin/dslx-fmt

        # xls standard library
        mkdir -p $out/lib/xls
        mv xls/dslx $out/lib/xls
    '';
  };
in
used_stdenv.mkDerivation {
  name = "build-environment";
  buildInputs = with pkgs;
    [
      gnuplot
      rustc
      xls
      sbcl

      llvmPackages_21.clang-tools  # clangd
    ];
  DSLX_STDLIB_PATH="${xls}/lib/xls/dslx/stdlib";

  # Possibly ':'-separated more paths to search
  DSLX_PATH="${xls}/lib";

}
