# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

load("@root//buck/shims:shims.bzl", "shims")
load(":devcontainer.bzl", "DEVCONTAINER")
load(":wolfi.bzl", "wolfi_apks")

shims.python_binary(
    name = "update",
    base_module = "",
    main = "update.py",
    visibility = ["PUBLIC"],
)

# The test does a plain 'import update', so the module has to land at the root
# of the package rather than under the default by-name/wo/wolfi base module.
shims.python_library(
    name = "update-lib",
    srcs = ["update.py"],
    base_module = "",
)

shims.python_binary(
    name = "update-test",
    base_module = "",
    main = "update_test.py",
    deps = [":update-lib"],
)

shims.run_test(
    name = "test-update",
    dep = ":update-test",
)

# Writes the closure locks that BUILD loads below, such as devcontainer.bzl.
shims.python_binary(
    name = "resolve",
    base_module = "",
    main = "resolve.py",
    visibility = ["PUBLIC"],
    deps = [":update-lib"],
)

shims.python_library(
    name = "resolve-lib",
    srcs = ["resolve.py"],
    base_module = "",
    deps = [":update-lib"],
)

shims.python_binary(
    name = "resolve-test",
    base_module = "",
    main = "resolve_test.py",
    deps = [":resolve-lib"],
)

shims.run_test(
    name = "test-resolve",
    dep = ":resolve-test",
)

# Pinned Wolfi packages: {package: (version, sha256 of the .apk)}.
# Grouped by consumer; the groups are documentation only — every pin
# becomes a `<package>.apk` target. See wolfi.bzl for the refresh story.

# The minimos base layer (src/images/minimos): systemd + dbus + the
# exe.dev boot contract's shells and mount tools, plus the shared
# libraries they link or dlopen.
MINIMOS_BASE = {
    "bash": ("5.3-r15", "7cdf100fd1f85ec311d43697f391fe89d27b00a15dfaaa0006157cf3934156df"),
    "ca-certificates-bundle": ("20261118-r0", "9f80b04ce76b30f83b890ed1d45700eaf1c236e046dddcee7df9d4d17806d7da"),
    # Time sync. Note the build is -NTS: authenticated network time is not
    # on the table with this package, which is one reason the base takes
    # its time from the hypervisor's PTP clock instead of the network.
    "chrony": ("4.9-r5", "db793a9306e367e96ad8ab629866a6becb57452fab4adcdb36a087c4aa925f46"),
    "dash": ("0.5.13.6-r0", "81c7ea36bd6f4e2de0c6adaa544c7b38ea39f3aae3682b909c76ad5bbe49e26e"),
    "dbus": ("1.16.6-r0", "1e2678f5fedc68147f2b26f194c14baebebe6839a7cf6c9c021bc769f725664c"),
    "dbus-libs": ("1.16.6-r0", "a750050d4c80cf4bc1a62cdda3200e9f18a59c5d2448497c0b48bccebdfc3335"),
    # Wolfi publishes glibc as one package stream per release. The plain
    # glibc names stopped at 2.43-r13, and the updater only follows the
    # names pinned here, so moving to the next release means renaming
    # every -2.44 pin. Other packages build against the newest release,
    # and minimos's cull.py fails the build when one needs a newer glibc
    # than this.
    "glibc-2.44": ("2.44-r41", "39ca6e728763b866655e962755f0eac35cc2d198d844fd4dd692919acc5578d9"),
    "glibc-2.44-locale-posix": ("2.44-r41", "0355b78c8cee3339cd746bfc7ae77170eaeae76ee645e4e639b805947637f646"),
    "ld-linux-2.44": ("2.44-r41", "a47fd529c7fc1d38c2c94c9fa19e4469a89d06b08cc0c08bcab597db510fbfe7"),
    "libacl1": ("2.4.0-r6", "6aad19e969262ce17378f8daee9e61ac4201171aea3fccd1a36a91f23ac785d3"),
    "libaudit": ("4.2.2-r1", "a6e93c20a552129ff9d6b17d16b284a9a70494073dac9d29b9560ea340bc60aa"),
    "libblkid": ("2.42.4-r4", "19e060bd4b682f3ed2f1b6e80116f52de5a25c5ee6b0d654b14ca46349bf4996"),
    # chronyd links libcap to drop capabilities. The apk metadata says
    # libpam, but that is pam_cap.so; the culled layer only ever keeps
    # libcap.so.2, which needs nothing but libc.
    "libcap": ("2.78-r5", "f01e125ef53f8d74e281f597da237853dc700d7773053dc727b418a849863095"),
    "libcap-ng": ("1.0-r0", "91b8c03eeda0ae8b16dca97c6d0c0f4a842f892b5d7bfcb8ed8bec4622c62019"),
    "libexpat1": ("2.11.0-r0", "0a87d75ca3924135a664ab40f7ef20e190c79bb776e8d0cc92dd5a90790f9a94"),
    "libgcc": ("16.2.0-r5", "7f1dccad3f1a722c83851447a0735c1607f2e06da2ce87c6e2e25ecd6af5daaa"),
    "liblz4-1": ("1.12.0-r0", "f5b80133d1fb7f49dbf8017d7a93d251fe41de148b51d4c5dfbd3f2ceb94c713"),
    "libmount": ("2.42.4-r4", "63a7a756ceecd039fa37bc6f384cf41077500b82d4664075388366ca5cc335c3"),
    "libpcre2-8-0": ("10.50-r0", "e46356f199d919df2e7a92b75c956c980eeb3b9cde21f7acbff3263d9a6d3f89"),
    "libseccomp": ("2.6.2-r0", "2994b8b3f6fb9d09b7619f2a059aa2aff30853a977fc71e56bd99fc857a2e610"),
    "libselinux": ("3.12.2-r0", "788e2c7f5873d09deb90f92564c5ab8d39e7046d7db10be7c4fda275c9fddc25"),
    "libsepol": ("3.12.2-r0", "3b908800e9c73a380d59c832507be5f76e277f25703cbedbc1320b1eb4f78ed5"),
    "libsystemd": ("261.3-r4", "54aceb13104106c2c0b63b3bb2a94ca413dd1bea59c9a52a0b2bb4cf2955fe48"),
    "libsystemd-shared": ("261.3-r4", "eb47d11265d2ceaeea8c2adc160e50cc4df09e1904540bfbad68f4184722144c"),
    "libzstd1": ("1.6.0-r0", "9ab570f55e0ec6f78a5bfd7200825ead94a225c2a7b19b6131b860e5b6522903"),
    "mount": ("2.42.4-r4", "95689a61c4ee09c8e231e978da9bfd930c1a5f68c560ff35d7c7d948228cb080"),
    "ncurses": ("6.6.20261226-r0", "3ffaefa9ab111796ed2caa7b7fe838cb8ae573b2d711dac2a4addcb8af72aa6b"),
    "ncurses-terminfo-base": ("6.6.20261226-r0", "7ed3d7aafcb2eda3a845f7d13325cd76d9aca395b62a7d562c8df1887afd1226"),
    # getent, which exe.dev's SSH server runs to find the login shell.
    "posix-libc-utils-bin-2.44": ("2.44-r41", "0df4ffb21afb02218178ef8dc47c2bbd24df692622cac6bd425cb78b00c3713e"),
    # Held at 261.3-r4: from 261.3-r5 on, Wolfi's systemd has TPM2 support
    # and starts units and sockets that minimos doesn't mask yet. All five
    # systemd packages have to be the same build.
    "systemd": ("261.3-r4", "96b7ddc4d1bfba531b6885ff86534170219796ed2aff9206450c6505f3616e75"),
    "systemd-logind-service": ("261.3-r4", "6c7eabdd312f7297acee5594fc45e36ac139e3a2903b35c56cc89b47813fcd7d"),
    "systemd-systemctl": ("261.3-r4", "511905e960df1bac3f6b98d81c8aa1035c00aeaec3910deb73d5f50d4d0c3c0f"),
    "umount": ("2.42.4-r4", "e3145bae78acae334fdfaccd9bb1a1f18c6c1521a4bb1137cd8031cf40fe37ed"),
    "util-linux-login": ("2.42.4-r4", "dddac4110ce02f8c71cfc841cc5731028d1de8be12fb3be118cf40aef80c8947"),
    "wolfi-baselayout": ("20230201-r31", "fd26a08c81e3aa25b95540ef12e1418e5d60efaa561ceee378e840eb52d980f6"),
}

# TLS libraries shared by the minimos example services. Everything pinned
# here links OpenSSL 4 (libcrypto.so.4). Wolfi still ships OpenSSL 3 with
# its own sonames, as openssl-3.6-libcrypto and openssl-3.6-libssl; the
# old names libcrypto3 and libssl3 stopped at 3.6.5-r5. Keep each process
# on one of the two.
CRYPTO = {
    # libcrypto.so.4 links brotli for certificate compression.
    #
    # 4.0.4-r6 is the last build of an OpenSSL release. Later builds are
    # weekly snapshots of the 4.0 branch (4.0.5_git<date>), which the
    # updater picks because they are newer.
    "openssl-4.0-libcrypto": ("4.0.4-r6", "296a3159bbee890ec724b6e74aa2e284d9981220ae0bff1d4b969bfc7da4e346"),
    "openssl-4.0-libssl": ("4.0.4-r6", "c9b59cf15830c37fe840d4939dce577e036508822f49da57f4ad596ebc445840"),
}

# minimos example: valkey. Wolfi has one package stream per minor release;
# the plain valkey name stopped at 8.1.2.
VALKEY = {
    "valkey-9.2": ("9.2.2-r1", "43ea41fefe9dae6a364f5e3b7f4d0e39b6ef713798c7f871f560b53dfb931104"),
    # The server package ships only valkey-server (+symlinks); the CLI —
    # the image's in-VM verification tool — is its own package.
    "valkey-9.2-cli": ("9.2.2-r1", "999caec58c22467590d4455e2a4fd4f05214ff17a080639a4c297ecff8df9ab6"),
}

# minimos example: memcached. libsasl2 itself only needs libc — the
# krb5/gdbm/sqlite tails hang off SASL plugins the cull never keeps.
MEMCACHED = {
    "cyrus-sasl-mit-libs": ("2.1.28-r6", "305dd1923d853e6fffe51d6f5723069725395602ea71d9c8a842bf1639147ce5"),
    "libevent": ("2.1.13-r4", "aeb3b014183ce5a60fb9ed6d4439df4e13bdc030eccfcdc5687ff3d1476521e4"),
    "memcached": ("1.6.47-r0", "6e1ec825e29fd05c794689c71d96ba68365a0704d3c88b35a197d4b87e8c2c82"),
}

# minimos example: nginx. libxcrypt, not the empty libcrypt1
# transition package, is what actually ships libcrypt.so.1.
NGINX = {
    "libxcrypt": ("4.5.2-r8", "6ce999e2025a1af2a31ff506128308f951e0653baab1a42d4fe8b793a5179af4"),
    "nginx-mainline": ("1.31.11-r0", "2a937484ed7ef48da3a09e3cbb1e36dfc203a742b05e0d9fe813f299b53826a0"),
    "nginx-mainline-mime-types": ("1.31.11-r0", "5e3ce77e1e8c0d0ee07aa8d359738beb64bb2dee8a70880a8233e59ffe9f683b"),
    "zlib": ("1.4-r1", "92bbadcb9a65f2a959209bb6369ed17a9619db787152a01e15a43add04f351fd"),
}

# minimos dev/agent images (src/images/minimos/examples/dev): an
# interactive userland — coreutils and friends, git, jq, ripgrep —
# plus the runtime libraries they link. GNU tar is packaged as
# "gnutar"; the krb5/ldap/sasl/gdbm/sqlite tail hangs off Wolfi's
# libcurl, which is built with GSSAPI and LDAP support.
DEVTOOLS = {
    # bwrap is the sandbox launcher Codex (and other agents) use for
    # command execution; it works unprivileged because minimos keeps
    # user namespaces enabled.
    "bubblewrap": ("0.13.1-r2", "418b810519a2f562a83a00e5e380ad92040c92cbcd69fc50a72865dc26a1768c"),
    "coreutils": ("9.13-r0", "362408513219d209f20ad027695c26667b5f98bcb47d32005e40d8dc9d578684"),
    "curl": ("8.24.0-r0", "9cd842c6d066736a83b54c8714528745ebdce921c0202425e87678eeb6e9c8de"),
    "diffutils": ("3.12-r11", "bdbabcc830666693ef151b591ff22139cb73aa36caf4fc579677880f71744b7d"),
    "findutils": ("4.11.0-r6", "2faa3d6d5aea985f403103ea193fc46a9048f2167f987367a905680c54415944"),
    "gawk": ("5.4.2-r1", "0f4616a832e48ce9db561e816ae9c073ac9d4042a18e68ffcca645f9b433614e"),
    "gdbm": ("1.26-r10", "b645403fdfe82cfa6ba393f787c233ec490a650d1ee203146863ab75e0409a59"),
    "git": ("2.98.0-r1", "e17dff48699032671a9d79132abe83fb86f4d51f1362ef8e9224c5f1b26d74b2"),
    "gnutar": ("1.35-r16", "9dc86d120c8119324636d0f114d3e46a726d8f848b015aafb62985b7e86d0472"),
    "grep": ("3.12-r12", "d8cf139a3eba9e352f7f99004fcea385689256ffd6368f3fc9f23abb612dc175"),
    "gzip": ("1.15-r3", "8803f3a3a37d51f027f371b151c4b08b6cbc9a681c8c47058d38d42ab57c2192"),
    "jq": ("1.8.2-r5", "715910a5257f248b131c151829d0131ca6e98b418c4d4d03c8506245dc594c52"),
    "keyutils-libs": ("1.6.3-r42", "be0d19577596f86376c49456bfc227e702eb2dc3d6cc6edde1799f932ab72076"),
    "krb5-libs": ("1.22.5-r0", "9afcba84d4ff5de5b8fa39f407ec178a6ae7cd71e34a2999b0e47dab392b3dd3"),
    "less": ("717-r0", "40fc226988e15219b0ac1d1c3f0a2647917879f2bb26d698995fc360b84f3069"),
    "libattr1": ("2.6.0-r6", "60e39b634fc58b381fd918a676531013f78258ef084a3a8ad89022ad44950a55"),
    "libbrotlicommon1": ("1.2.1-r4", "62a2f8a4184ddeed18f0c2324dea8f5fa900f11d06bc90c308ad7d8e62b49fd6"),
    "libbrotlidec1": ("1.2.1-r4", "c5b35b2a4f600ea1f86dc7d2462d87ab1fab93b68972c4a6790ac81372e9f85a"),
    "libbrotlienc1": ("1.2.1-r4", "2f450864ebf33f1f363b7b288fdfab8782aac3466dc47236f53e2c9035f06e27"),
    "libcom_err": ("1.47.4-r6", "d98a033b8d295de174b227e95799ed70e1004400517d0d4613e30c1633cc22a3"),
    "libcurl-openssl4": ("8.24.0-r0", "319f9dccfe0425dce677cb5bf5f78939d15d0211dfaa6f6c08af4804e5304575"),
    "libidn2": ("2.3.8-r13", "a741d4d209b1bdce23273fc95f043a761583a9a4078dc546fc107d1746d85f1e"),
    "libjq1": ("1.8.2-r5", "016336e691e4f88ff57754c595a9778a8ebb333e76e107471d118e4ef655e76b"),
    # Wolfi split openldap into one package stream per release, like
    # glibc; the plain libldap name stopped at 2.6.10. libcurl needs the
    # 2.7 stream, the one built against OpenSSL 4.
    "libldap-2.7": ("2.7.2-r2", "3ef58b9556f0a843a0388b921ca9605c8e089d88c0f0387f1459a39351cfa3d9"),
    "libnghttp2-14": ("1.72.0-r0", "2992d3991f59c2760c95bee018132964f54b14fab29f19dabe85296c4aadc7e1"),
    "libproc-2-0": ("4.0.8-r0", "cb9627b3a50e00639a952d04214bfc4db9207f0bcf96b1b70366420d67c215b1"),
    "libpsl": ("0.23.3-r5", "4e27b737c41321d8b15936855424cba5cc4ba7776d3dc96d5d9d178e14b97f2b"),
    "libunistring": ("1.5-r1", "47fc3178f98aa8add902e4912a4244e89d37095c46dee1a86e720459b4473a0c"),
    "libverto": ("0.3.2-r12", "2824c65817566ef6bad0fc9527410567a050ecaf9f0570228417ee2076bd95f5"),
    "nghttp3": ("1.20.0-r0", "1d9ae74f6894ebc53f626f04e451586a72585958548b209d983397a42764f0b1"),
    "ngtcp2": ("1.27.1-r0", "db6e609fcc6601013da462517c1255c9905d5005c1dc3023b73a6c05e0991f1e"),
    "oniguruma": ("6.9.10-r8", "8762c00daf48eb0da9edd61a3bf996950c27237a61b6cd0b9d99be367d1a4f3b"),
    "patch": ("2.8.1-r2", "d3e52236367a2c42ac4121aa1609a8a43966f451330efa60537325c322483269"),
    "procps": ("4.0.8-r0", "4abbe99b8d3ebb2f248a4489705bc5541f854d74d4eda40ce11f22b84d4cbe18"),
    "ripgrep": ("16.0.0-r4", "bdfa707aa4c5813dd141fb6780ac8b784047fd6f3a3ce95a6010629e05830ec8"),
    "sed": ("4.10-r6", "63a6aecce304087187343e16ff3f23f367b5df435e186e01d51de6db95a8af77"),
    "sqlite-libs": ("3.55.0-r0", "85ca4d50b085b857b3aa7329624c728ce8b4d46d8c97c60486c1175b1d9713d5"),
    "xz": ("5.8.5-r0", "7ae9672ae2caa32d598d34dfa637b0bb8ba90f0bb699ccf967c27ba396ba5e07"),
}

# minimos container host (src/images/minimos/examples/container-host):
# containerd and its clients, plus the CNI plugins and iptables that
# container networking shells out to. Wolfi carries containerd under
# versioned package names (containerd-2, ctr-2) so a pin tracks one
# major series; the OCI runtime itself is gVisor, which Wolfi does not
# package — it is pinned from upstream's release bucket in that image's
# BUILD file. iptables is here for its nft-backend multi binary: the
# platform kernel has nf_tables built in, which matters because minimos
# latches module loading off before anything could load one.
CONTAINERS = {
    "cni-plugins": ("1.10.0-r2", "0f9ded6af632a2ccb7fbc10e5f8aa9e11172893f8a0f5e7d45bb300d00b4387f"),
    "containerd-2": ("2.4.4-r0", "bbe08bf88d9f952e55766c6a79e3f0cd46f00ce1756fa6d1241666282f591d7b"),
    "ctr-2": ("2.4.4-r0", "d72fe442323f412b502e4bbff17e7289b761803b25968ce59da8fc2c766bd398"),
    "iptables": ("1.8.13-r7", "eaf9d78a885111c3b029f396ae0647e64220624c317f61c5467ebe22075e1006"),
    "libmnl": ("1.0.5-r11", "e319a17b331f9711df62793716ac4059c0f852ef007176888edf857f4f174d26"),
    "libnftnl": ("1.3.2-r4", "cd265f14472ea2337076db059ffed9b2f054f2816982c9dd831dbeba4e59f825"),
    "nerdctl": ("2.4.5-r0", "190a2a6a02d540e62f82fbae6b5ffc8307e9862f1c4502725e891bd58c44928b"),
}

# Packages only the devcontainer installs, pinned here because the resolver
# would otherwise choose the wrong build: it takes the newest one, and any
# package that provides a name.
DEVCONTAINER_PINS = {
    # 2.91 is a development series; 2.90 is the current stable one.
    "glib": ("2.90.1-r3", "4d6b1f7972d2ba58af35535e7714442156fa105bfe7f12cd6badb91729f5f915"),
    # git and glib want glibc-iconv-common, which every glibc stream
    # provides. The converters have to match the pinned glibc.
    "glibc-2.44-iconv-common": ("2.44-r41", "1b5b75b1183d67a9bdbc9b652729bbb467e23e201b8e3e65c9b01ba8245649f2"),
}

wolfi_apks(MINIMOS_BASE)

wolfi_apks(CRYPTO)

wolfi_apks(VALKEY)

wolfi_apks(MEMCACHED)

wolfi_apks(NGINX)

wolfi_apks(DEVTOOLS)

wolfi_apks(CONTAINERS)

wolfi_apks(DEVCONTAINER_PINS)

# The devcontainer (src/images/devcontainer) adds the packages its closure
# needs beyond the pins above. resolve.py generates devcontainer.bzl from
# that image's packages.txt; rerun it after bumping the pins here.
wolfi_apks(DEVCONTAINER)
