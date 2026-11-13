{
  lib,
  stdenv,
  swift,
}:
stdenv.mkDerivation {
  pname = "enclave-agent";
  version = "0.1.0";

  src = ./main.swift;
  dontUnpack = true;

  nativeBuildInputs = [ swift ];

  buildPhase = ''
    runHook preBuild
    swiftc -O -o enclave-agent "$src"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 enclave-agent "$out"/bin/enclave-agent
    runHook postInstall
  '';

  meta = {
    description = "ssh-agent with Secure Enclave keys that shows which app and command is asking";
    homepage = "https://github.com/onnimonni/dotfiles";
    license = lib.licenses.mit;
    platforms = lib.platforms.darwin;
    mainProgram = "enclave-agent";
  };
}
