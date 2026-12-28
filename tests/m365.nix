# Runs m365/Set-Signatures.ps1 against fake Exchange commands (tests/m365).
{ pkgs }:
let
  inherit (pkgs) lib;
in
pkgs.runCommand "m365-signatures"
  {
    nativeBuildInputs = [ pkgs.powershell ];
    src = lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions [
        ../ad/org.json
        ../m365
        ./m365
      ];
    };
  }
  ''
    export HOME=$TMPDIR
    pwsh -NoProfile -NonInteractive -File $src/tests/m365/run.ps1
    touch $out
  ''
