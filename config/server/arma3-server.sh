#!/bin/bash
exec /game/arma3server_x64 \
    -par=arma.par          \
    -name=Server           \
    -config=server.cfg     \
    -profiles=profiles     \
    -noSplash              \
    -noPause               \
    -showScriptErrors      \
    -checkSignatures       \
    -debug                 \
    -filePatching          \
    -cpuCount=2            \
    -port=2302
