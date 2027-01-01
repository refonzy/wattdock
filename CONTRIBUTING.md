# Contributing

Feedback is welcome, especially on different Mac models and macOS releases. Please report the macOS version, hardware model and minimal steps to reproduce. Never post private device identifiers or other sensitive information.

Build and run tests with `bash scripts/build.sh`. Read-only monitoring is the design boundary; do not add undocumented USB power writes, kernel extensions or privileged helpers without a separately reviewed design.
