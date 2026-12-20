import json
import os
import subprocess
import sys


IOS_VERSION = os.environ["TESTFLIGHT_SIMULATOR_IOS"]
RUNTIME_ID = "com.apple.CoreSimulator.SimRuntime.iOS-" + IOS_VERSION.replace(".", "-")
DEVICE_NAME = os.environ["TESTFLIGHT_SIMULATOR_NAME"]
DEVICE_TYPE = os.environ["TESTFLIGHT_SIMULATOR_TYPE"]


def inventory():
    output = subprocess.check_output(["xcrun", "simctl", "list", "--json"], text=True)
    data = json.loads(output)
    return {key: data[key] for key in ("runtimes", "devices")}


def has_runtime(simulators):
    return any(
        runtime["identifier"] == RUNTIME_ID and runtime["isAvailable"]
        for runtime in simulators["runtimes"]
    )


def main(*, fresh=False):
    simulators = {}
    try:
        simulators = inventory()
        if not has_runtime(simulators):
            print(f"Installing the iOS {IOS_VERSION} simulator runtime", file=sys.stderr)
            subprocess.run(
                ["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", IOS_VERSION],
                check=True,
                stdout=sys.stderr,
            )
            simulators = inventory()
            if not has_runtime(simulators):
                raise RuntimeError(
                    f"The iOS {IOS_VERSION} simulator runtime is unavailable after installation"
                )

        devices = simulators["devices"].get(RUNTIME_ID, [])
        for device in devices:
            if not fresh and device.get("deviceTypeIdentifier") == DEVICE_TYPE and device["isAvailable"]:
                return device["udid"]

        print(f"Creating an {DEVICE_NAME} simulator for iOS {IOS_VERSION}", file=sys.stderr)
        udid = subprocess.check_output(
            ["xcrun", "simctl", "create", DEVICE_NAME, DEVICE_TYPE, RUNTIME_ID], text=True
        ).strip()
        simulators = inventory()
        if any(
            device["udid"] == udid and device["isAvailable"]
            for device in simulators["devices"].get(RUNTIME_ID, [])
        ):
            return udid
        raise RuntimeError(f"The new {DEVICE_NAME} simulator for iOS {IOS_VERSION} is unavailable")
    except (subprocess.CalledProcessError, RuntimeError) as error:
        print(f"Simulator setup failed: {error}", file=sys.stderr)
        print(f"Last simulator inventory:\n{json.dumps(simulators, indent=2)}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    print(main(fresh=sys.argv[1:] == ["--fresh"]))
