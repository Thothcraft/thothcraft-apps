# Moved

The necklace (omi CV1) firmware now lives in
[Thothcraft/thothcraft-iot `firmware/necklace`](https://github.com/Thothcraft/thothcraft-iot/tree/main/firmware/necklace)
with full history.

## Canonical prevention artifacts

The safety gates moved with the source, and are run by
[the IoT necklace-host CI job](https://github.com/Thothcraft/thothcraft-iot/blob/main/.github/workflows/ci.yml).
For the failure-class registry, this index points to the actual regression
artifacts, not replacements for the tests.

- **FC-device-mute-cleared-on-disconnect**: [test_capture_mute_settings.c](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/omi/tests/test_capture_mute_settings.c).
- **FC-callback-replenishes-link-retry-budget**: [conn_params_regression.c](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/omi/tests/host/conn_params_regression.c), [run_host_regressions.py](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/omi/tests/run_host_regressions.py).
- **FC-unqualified-bootloader-in-wire-image**: [cv1_bootloader.py](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/scripts/ci/cv1_bootloader.py), [test_cv1_bootloader.py](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/scripts/ci/test_cv1_bootloader.py), [test_cv1_release.py](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/scripts/ci/test_cv1_release.py).
- **FC-status-poll-commits-buffered-storage**: [test_storage.c](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/omi/tests/test_storage.c), [test_sd_card.c](https://github.com/Thothcraft/thothcraft-iot/blob/main/firmware/necklace/omi/tests/test_sd_card.c).
