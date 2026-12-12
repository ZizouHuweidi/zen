# Configure the boot settings required by Easy Anti-Cheat v2
setup-eac:
    #!/usr/bin/bash
    set -euo pipefail
    export LC_ALL=C

    secure_boot=$(mokutil --sb-state)
    if [[ $secure_boot != 'SecureBoot enabled' && $secure_boot != 'SecureBoot disabled' ]]; then
        echo "Enable Secure Boot in UEFI with the standard platform keys, then rerun ujust setup-eac." >&2
        exit 1
    fi

    if rpm -q ublue-os-nvidia-addons >/dev/null; then
        # mokutil --test-key can return failure even when it prints that the key is enrolled.
        fingerprint=$(openssl x509 -inform DER -in /etc/pki/akmods/certs/akmods-ublue.der -noout -sha1 -fingerprint)
        fingerprint=${fingerprint#*=}
        enrolled_keys=$(mokutil --list-enrolled)
        if ! grep -Fqi "SHA1 Fingerprint: $fingerprint" <<< "$enrolled_keys"; then
            pending_keys=$(mokutil --list-new)
            if ! grep -Fqi "SHA1 Fingerprint: $fingerprint" <<< "$pending_keys"; then
                if ! read -r -p 'The Universal Blue NVIDIA key is missing. Queue enrollment now? [y/N] ' answer || [[ $answer != [yY] && ${answer,,} != yes ]]; then
                    echo 'Key enrollment is required. Rerun ujust setup-eac when ready.' >&2
                    exit 1
                fi
                ujust enroll-secure-boot-key
                pending_keys=$(mokutil --list-new)
                if ! grep -Fqi "SHA1 Fingerprint: $fingerprint" <<< "$pending_keys"; then
                    echo 'The enrollment request was not queued. Check the output above and retry.' >&2
                    exit 1
                fi
            fi
            echo 'Reboot and confirm the Universal Blue key in MokManager. Make sure Secure Boot is enabled, then rerun ujust setup-eac.'
            exit 0
        fi
    fi

    if [[ $secure_boot != 'SecureBoot enabled' ]]; then
        echo 'Enable Secure Boot in UEFI, boot back into Zen, then rerun ujust setup-eac.' >&2
        exit 1
    fi
    if [[ ! -r /sys/class/tpm/tpm0/tpm_version_major || $(cat /sys/class/tpm/tpm0/tpm_version_major) != 2 ]]; then
        echo 'TPM 2.0 was not detected. Check TPM, Intel PTT, or AMD fTPM in UEFI.' >&2
        exit 1
    fi
    if [[ ! -e /sys/kernel/security/tpm0/binary_bios_measurements ]]; then
        echo 'No TPM boot event log was found. Check that the firmware and bootloader support measured boot.' >&2
        exit 1
    fi
    if ! grep -Eq '(^|,)bpf(,|$)' /sys/kernel/security/lsm; then
        echo 'BPF LSM is inactive. Check any lsm= override before rerunning ujust setup-eac.' >&2
        exit 1
    fi
    read -r kernel_taint </proc/sys/kernel/tainted
    if (( kernel_taint & (1 << 13) )); then
        echo 'An unsigned kernel module was loaded this boot. Boot with trusted modules before setting up EAC.' >&2
        exit 1
    fi

    required=(lockdown=integrity iommu.passthrough=0 intel_iommu=on sysctl.kernel.kexec_load_disabled=1)
    next_args=$(rpm-ostree kargs)
    read -r -a next_args <<< "$next_args"
    read -r -a running_args </proc/cmdline
    changes=()
    reboot_needed=false

    for required_arg in "${required[@]}"; do
        key=${required_arg%%=*}
        for arg in "${next_args[@]}"; do
            if [[ $arg == iommu=pt || $arg == iommu=off || ( ${arg%%=*} == "$key" && $arg != "$required_arg" ) ]]; then
                echo "Conflicting boot argument '$arg'. Resolve it with rpm-ostree kargs, then rerun ujust setup-eac." >&2
                exit 1
            fi
        done
        if ! printf '%s\n' "${next_args[@]}" | grep -Fxq "$required_arg"; then
            changes+=("--append-if-missing=$required_arg")
        fi
        if ! printf '%s\n' "${running_args[@]}" | grep -Fxq "$required_arg"; then
            reboot_needed=true
        fi
    done

    if (( ${#changes[@]} )); then
        sudo rpm-ostree kargs "${changes[@]}"
        echo 'EAC boot arguments staged. Reboot and rerun ujust setup-eac to verify them.'
    elif $reboot_needed; then
        echo 'EAC boot arguments are already staged. Reboot and rerun ujust setup-eac.'
    else
        if ! compgen -G '/sys/kernel/iommu_groups/*' >/dev/null; then
            echo 'No IOMMU groups were found. Check Intel VT-d or AMD IOMMU in UEFI.' >&2
            exit 1
        fi
        if ! grep -Fq '[integrity]' /sys/kernel/security/lockdown || [[ $(cat /proc/sys/kernel/kexec_load_disabled) != 1 ]]; then
            echo 'The running kernel did not apply integrity lockdown or disable kexec. Check the boot configuration.' >&2
            exit 1
        fi
        echo 'Zen boot checks passed. Launch Fortnite through Epic Games Launcher to complete EAC setup and verify attestation.'
    fi
