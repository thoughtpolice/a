// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

package main

import (
	"fmt"
	"net/url"
	"strings"
)

type subjectKind uint8

const (
	genericSubject subjectKind = iota
	rustSubject
	npmSubject
	wolfiSubject
	nugetSubject
)

type osvPackage struct {
	PURL string `json:"purl"`
}

type osvQuery struct {
	Commit    string      `json:"commit,omitempty"`
	Version   string      `json:"version,omitempty"`
	Package   *osvPackage `json:"package,omitempty"`
	PageToken string      `json:"page_token,omitempty"`
}

func (q osvQuery) validate() error {
	hasCommit := q.Commit != ""
	hasPackage := q.Package != nil && q.Package.PURL != ""
	if hasCommit == hasPackage {
		return fmt.Errorf("query must contain exactly one of commit or package purl")
	}
	if hasCommit && q.Version != "" {
		return fmt.Errorf("commit query must not contain a version")
	}
	if hasPackage {
		if q.Version == "" {
			return fmt.Errorf("package query is missing a version")
		}
		if err := validatePURL(q.Package.PURL); err != nil {
			return err
		}
	}
	return nil
}

func validatePURL(purl string) error {
	if !strings.HasPrefix(purl, "pkg:") {
		return fmt.Errorf("invalid purl %q: must start with pkg:", purl)
	}
	base := strings.SplitN(purl, "?", 2)[0]
	base = strings.SplitN(base, "#", 2)[0]
	if strings.Contains(base, "@") {
		return fmt.Errorf("invalid purl %q: version must be supplied separately", purl)
	}
	return nil
}

type subject struct {
	Kind    subjectKind
	Name    string
	Display string
	Query   osvQuery
}

type vulnerabilityRef struct {
	ID       string `json:"id"`
	Modified string `json:"modified,omitempty"`
}

type vulnerability struct {
	ID        string   `json:"id"`
	Aliases   []string `json:"aliases"`
	Summary   string   `json:"summary"`
	Details   string   `json:"details"`
	Withdrawn string   `json:"withdrawn"`
}

type exception struct {
	ID     string
	Reason string
}

// genericExceptions accepts advisories against the packages declared under
// third-party//by-name. Every entry needs a reason and an exit condition, the
// same as the lists below.
var genericExceptions = []exception{
	// Four OSS-Fuzz crashes in wabt that upstream has not fixed. Each OSV range
	// names an introduced commit and no fixed commit, so every release through
	// 1.0.41 is affected and there is no newer tag to bump to. Reaching any of
	// them takes a hostile .wasm, and depot only runs the wabt tools over the
	// .wat inputs checked in next to them. Remove these once upstream closes the
	// reports.
	{
		ID:     "OSV-2022-916",
		Reason: "wabt container-overflow write in interp::BinaryReaderInterp::BeginFunctionBody; OSS-Fuzz 51565 is open with no fix",
	},
	{
		ID:     "OSV-2022-1263",
		Reason: "wabt null-dereference read with no reported crash stack; OSS-Fuzz 54424 is open with no fix",
	},
	{
		ID:     "OSV-2023-346",
		Reason: "wabt out-of-bounds write growing interp::HandlerDesc storage; OSS-Fuzz 58344 is open with no fix",
	},
	{
		ID:     "OSV-2024-398",
		Reason: "wabt use of an uninitialized value in BinaryReaderObjdump::PrintInitExpr; OSS-Fuzz 65975 is open with no fix",
	},
	// Three OSS-Fuzz crashes in QEMU's device models, open upstream. As with
	// wabt, each range names an introduced commit and no fixed one, so every
	// release since is affected. third-party//by-name/qe/qemu builds neither
	// the MegaRAID SAS nor the SD host controller model, and virtio-gpu, which
	// it does build, can only be driven there by the guest: the emulators are
	// for local firmware and OS development on guests the developer controls.
	// Remove these once upstream closes the reports.
	{
		ID:     "OSV-2021-820",
		Reason: "QEMU virtio-gpu out-of-bounds read in virtio_gpu_disable_scanout, reachable only from the guest; OSS-Fuzz 34831 is open with no fix",
	},
	{
		ID:     "OSV-2022-581",
		Reason: "QEMU megasas heap overflow in megasas_map_sgl, a device the depot's QEMU does not build; OSS-Fuzz 49086 is open with no fix",
	},
	{
		ID:     "OSV-2023-390",
		Reason: "QEMU sdhci heap overflow in sdhci_write, a device the depot's QEMU does not build; OSS-Fuzz 58813 is open with no fix",
	},
}

// NuGet packages under third-party//csharp, scanned from nuget.lock.
var nugetExceptions = []exception{}

var rustExceptions = []exception{
	// Two unmaintained crates the iroh libraries bring in, with no release to
	// move to: postcard 1.1.3, the newest, takes heapless 0.7 with its `cas`
	// feature, and genawaiter 0.99.1, the newest, which bao-tree and
	// iroh-blobs build on, takes proc-macro-error for its macros. heapless
	// only uses atomic-polyfill on targets without atomic compare-and-swap,
	// which depot never builds for (no rule exists for it), and
	// proc-macro-error only runs at build time. Remove these once postcard
	// moves to heapless 0.8+ and bao-tree/iroh-blobs drop genawaiter.
	{
		ID:     "RUSTSEC-2023-0089",
		Reason: "atomic-polyfill is unmaintained; a cfg(no atomic CAS) dependency of heapless 0.7 via postcard 1.1.3 (iroh), never built for depot's targets, awaiting a postcard release on heapless 0.8+",
	},
	{
		ID:     "RUSTSEC-2024-0370",
		Reason: "proc-macro-error is unmaintained; a build-time dependency of genawaiter's macros via bao-tree and iroh-blobs, awaiting their move off genawaiter",
	},
	{
		ID:     "RUSTSEC-2024-0388",
		Reason: "derivative is unmaintained; pulled in by starlark-rust, awaiting upstream migration",
	},
	{
		ID:     "RUSTSEC-2024-0436",
		Reason: "paste is unmaintained; pulled in by foyer-storage and starlark, awaiting upstream migration",
	},
	{
		ID:     "RUSTSEC-2025-0057",
		Reason: "fxhash is unmaintained; pulled in by starlark_map, awaiting upstream migration",
	},
	{
		ID:     "RUSTSEC-2025-0141",
		Reason: "bincode 1.x is unmaintained; pulled in by foyer, awaiting an upstream bincode 2.x migration",
	},
	{
		ID:     "RUSTSEC-2026-0253",
		Reason: "lru use-after-free in LruCache::pop(); fixed in lru 0.18.2, but sapling-streampager 0.12 (via jj-cli) requires lru 0.16, awaiting an upstream streampager bump",
	},
	// The im-rc stack is unmaintained with no fixed releases -- every version
	// is affected -- and enters through egglog, which builds its persistent
	// data structures on im-rc. Remove these once egglog drops im-rc.
	{
		ID:     "RUSTSEC-2026-0247",
		Reason: "bitmaps is unmaintained; pulled in by egglog via im-rc and sized-chunks, awaiting an upstream egglog migration",
	},
	{
		ID:     "RUSTSEC-2026-0250",
		Reason: "im-rc is unmaintained; pulled in by egglog, awaiting an upstream egglog migration",
	},
	{
		ID:     "RUSTSEC-2026-0251",
		Reason: "sized-chunks is unmaintained; pulled in by egglog via im-rc, awaiting an upstream egglog migration",
	},
	{
		ID:     "RUSTSEC-2026-0255",
		Reason: "sized-chunks panic-safety unsoundness in Chunk/RingBuffer/InlineArray; no fixed release exists, pulled in by egglog via im-rc, awaiting an upstream egglog migration",
	},
	// unsafe-libyaml is archived upstream, with 0.2.11 as its last release. It
	// arrives through slatedb, which turns on figment's yaml provider
	// (serde_yaml) unconditionally for loading Settings from files. The cache
	// server, slatedb's only user, builds its Settings in code, so the YAML
	// parser never runs. Remove this once slatedb or figment drops serde_yaml.
	{
		ID:     "RUSTSEC-2024-0449",
		Reason: "unsafe-libyaml is unmaintained; pulled in by slatedb via figment and serde_yaml for settings files the cache server never loads, awaiting slatedb/figment moving off serde_yaml",
	},
	// chrono's maintainers have retired it, and humantime, which they also
	// kept, with it: every version of both is affected and neither has a
	// successor release. chrono is what object_store, slatedb, s3s,
	// serde_with, cedar-policy, egglog and iroh-blobs keep time with, and
	// depot's own code follows them; humantime arrives through object_store
	// and console-subscriber. Neither advisory reports a defect. Remove these
	// once those crates move to jiff or time and depot's code can follow.
	{
		ID:     "RUSTSEC-2026-0543",
		Reason: "chrono is unmaintained, with no defect reported; object_store, slatedb, s3s, serde_with, cedar-policy, egglog and iroh-blobs require it, awaiting their move to jiff or time",
	},
	{
		ID:     "RUSTSEC-2026-0542",
		Reason: "humantime is unmaintained, with no defect reported; pulled in by object_store and console-subscriber, awaiting their move off it",
	},
	// Nine unsound corners of heapless's containers, all fixed in 0.9.4. Two
	// older copies remain: 0.7.17 under postcard 1.1.3 (iroh), the newest
	// postcard 1, and 0.8.0 under faster-hex 0.10.1, which gix-hash and
	// gix-packetline require. Outside its tests postcard only names
	// heapless::Vec<u8, N> and heapless::String<N>, as the output of to_vec
	// and for MaxSize; faster-hex only returns heapless::String<N> from
	// hex_string. Nothing else in the graph depends on heapless, so none of
	// SortedLinkedList, spsc, IndexMap, Deque, HistoryBuf or the pools is
	// ever instantiated, and the one advisory that touches Vec (its
	// IntoIter's Drop, RUSTSEC-2026-0577) needs an element whose own Drop
	// panics, which u8 has not got. Remove these once postcard 2 reaches iroh
	// and gix moves to faster-hex 2.
	{
		ID:     "RUSTSEC-2026-0574",
		Reason: "heapless SortedLinkedList FindMutView::pop use-after-free; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0575",
		Reason: "heapless spsc peek data race; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0576",
		Reason: "heapless IndexMap::truncate leaves stale indices; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0577",
		Reason: "heapless containers left inconsistent by an element whose Drop panics; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0578",
		Reason: "heapless SortedLinkedList::zeroize leaves the list inconsistent; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0579",
		Reason: "heapless Deque::try_from of a full array; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0580",
		Reason: "heapless pool treiber stack race; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0581",
		Reason: "heapless Deque::make_contiguous breaks its invariants; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	{
		ID:     "RUSTSEC-2026-0582",
		Reason: "heapless IndexMap::insert on a map of u16::MAX elements; fixed in 0.9.4, but postcard 1.1.3 (iroh) requires 0.7 and faster-hex 0.10.1 (gix) 0.8, and they only use Vec<u8, N> and String<N>, which it does not touch",
	},
	// zbus 6 absorbed zvariant (as zbus::wire), its derive macros and
	// zbus_names (as zbus::names), so the standalone crates get no more
	// releases. They arrive through accesskit's Linux backend, which quad's
	// window uses for screen readers: accesskit_unix 0.24.1 and atspi-common
	// 0.14.0, the newest, are both still on zbus 5. The advisories name no
	// flaw, only the end of maintenance. Remove these once accesskit_unix and
	// atspi move to zbus 6.
	{
		ID:     "RUSTSEC-2026-0370",
		Reason: "zvariant is unmaintained, merged into zbus 6; pulled in by accesskit_unix and atspi on zbus 5, awaiting their move to zbus 6",
	},
	{
		ID:     "RUSTSEC-2026-0371",
		Reason: "zbus_names is unmaintained, merged into zbus 6; pulled in by accesskit_unix and atspi on zbus 5, awaiting their move to zbus 6",
	},
	{
		ID:     "RUSTSEC-2026-0372",
		Reason: "zvariant_derive is unmaintained, merged into zbus 6; pulled in by accesskit_unix and atspi on zbus 5, awaiting their move to zbus 6",
	},
}

// npmExceptions accepts advisories against packages in a package-lock.json
// passed with -npm-lock. Every entry needs a reason and an exit condition,
// the same as the Rust list above.
var npmExceptions []exception

// OSV still reports these two GNU tar vulnerabilities against Wolfi's latest
// 1.35-r12, with no fixed version in either range. Accept them temporarily for
// the minimos development images: avoid incremental restores (-g/-G) with
// untrusted input or local writers, and do not rely on --one-top-level to
// confine hard links. Remove these when a fixed Wolfi version clears OSV.
// https://access.redhat.com/security/cve/CVE-2026-18477
// https://access.redhat.com/security/cve/CVE-2026-18508
// Chainguard publishes separate IDs for x86_64 and aarch64; both are returned
// by OSV's Wolfi package query.
var wolfiExceptions = []exception{
	{
		ID:     "CGA-482f-jcpj-938x",
		Reason: "GNU tar CVE-2026-18508: --one-top-level does not confine hard links; temporarily accepted for development images until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-g36v-8pg9-6573",
		Reason: "GNU tar CVE-2026-18508: --one-top-level does not confine hard links; temporarily accepted for development images until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hgrg-pr2j-rw66",
		Reason: "GNU tar CVE-2026-18477: incremental restore rename race with local writers; temporarily accepted for development images until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mj3q-7hxc-pp4g",
		Reason: "GNU tar CVE-2026-18477: incremental restore rename race with local writers; temporarily accepted for development images until a fixed Wolfi version clears OSV",
	},
	// libexpat 2.11.0 advisories filed December 2026. Chainguard lists them
	// all as "pending upstream fix" and 2.11.0-r0 is Wolfi's newest build.
	// minimos ships libexpat1 only for dbus, which parses its own config
	// files; the devcontainer has it for git. Neither parses untrusted XML.
	// Remove these when a fixed Wolfi libexpat1 clears OSV.
	{
		ID:     "CGA-63cx-pp5h-g7v3",
		Reason: "libexpat1 CVE-2026-137951: out-of-bounds read in storeSelfEntityValue; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jjp2-fcfv-6qhw",
		Reason: "libexpat1 CVE-2026-137951: out-of-bounds read in storeSelfEntityValue; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7277-4rgw-f2cf",
		Reason: "libexpat1 CVE-2026-139881: short /dev/urandom read weakens the hash salt; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-gprm-jj6v-qrhg",
		Reason: "libexpat1 CVE-2026-139881: short /dev/urandom read weakens the hash salt; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9q42-pjc3-4q8c",
		Reason: "libexpat1 CVE-2026-141595: denial of service via storeAtts default attributes; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-q5jg-3m24-m822",
		Reason: "libexpat1 CVE-2026-141595: denial of service via storeAtts default attributes; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9w7c-fxr5-8gfq",
		Reason: "libexpat1 CVE-2026-141596: NULL dereference on entity CDATA suspension; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-q348-w5mw-47xj",
		Reason: "libexpat1 CVE-2026-141596: NULL dereference on entity CDATA suspension; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jx85-7mw9-46f9",
		Reason: "libexpat1 CVE-2026-137992: denial of service via duplicate defineAttribute declarations; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-v8pw-cvpg-43wc",
		Reason: "libexpat1 CVE-2026-137992: denial of service via duplicate defineAttribute declarations; no fixed Wolfi version, and minimos (dbus) and the devcontainer (git) parse no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	// libxml2 advisories against every release through 2.15.4, so no fixed
	// build exists; Chainguard has them at "detection". Only the devcontainer
	// installs libxml2, as a library dependency, and it parses no untrusted
	// XML there. Remove these when a fixed Wolfi libxml2 clears OSV.
	{
		ID:     "CGA-7fwm-3gwx-874x",
		Reason: "libxml2 CVE-2026-137073: double free in xmlReaderNewWalker after xmlTextReaderClose; no fixed release, and only the devcontainer installs it and parses no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xxg5-69j3-3rhh",
		Reason: "libxml2 CVE-2026-137073: double free in xmlReaderNewWalker after xmlTextReaderClose; no fixed release, and only the devcontainer installs it and parses no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mv9q-93gv-434f",
		Reason: "libxml2 CVE-2026-137082: NULL dereference in xmlParseStartTag2 on parser context reuse after SAX1; no fixed release, and only the devcontainer installs it and parses no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qv7r-pf25-j8p3",
		Reason: "libxml2 CVE-2026-137082: NULL dereference in xmlParseStartTag2 on parser context reuse after SAX1; no fixed release, and only the devcontainer installs it and parses no untrusted XML, accepted until a fixed Wolfi version clears OSV",
	},
	// GCC 16.2 libstdc++ advisories, all "pending upstream fix" in Chainguard;
	// 16.2.0-r1 is the pinned devcontainer toolchain. Only the devcontainer
	// installs these packages, to build and run the repository's own code.
	// Remove these when a fixed Wolfi libstdc++ clears OSV.
	{
		ID:     "CGA-396v-7vrh-xr27",
		Reason: "libstdc++ CVE-2026-125709: streambuf left inconsistent after an overflow I/O error; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4cjg-6276-qv2j",
		Reason: "libstdc++ CVE-2026-125709: streambuf left inconsistent after an overflow I/O error; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-m498-2mcj-cwcc",
		Reason: "libstdc++ CVE-2026-115456: out-of-bounds read in std::from_chars; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mxrq-8359-fj56",
		Reason: "libstdc++ CVE-2026-115456: out-of-bounds read in std::from_chars; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4mx2-cxx2-pq9p",
		Reason: "libstdc++-dev CVE-2026-125709: streambuf left inconsistent after an overflow I/O error; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vhjr-6xxc-7mch",
		Reason: "libstdc++-dev CVE-2026-125709: streambuf left inconsistent after an overflow I/O error; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9mq5-r75x-xrrv",
		Reason: "libstdc++-dev CVE-2026-115456: out-of-bounds read in std::from_chars; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j5wv-3x6m-95x7",
		Reason: "libstdc++-dev CVE-2026-115456: out-of-bounds read in std::from_chars; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-5r8f-3mv4-fgg2",
		Reason: "libstdc++-dev CVE-2026-114691: integer wrap in the std::vector<bool> size constructor; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xcm9-hp3j-xr8q",
		Reason: "libstdc++-dev CVE-2026-114691: integer wrap in the std::vector<bool> size constructor; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9vf8-8jh4-hqm7",
		Reason: "libstdc++-dev CVE-2026-114690: out-of-bounds access in the parallel-mode std::search; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jpm5-wq8q-46mw",
		Reason: "libstdc++-dev CVE-2026-114690: out-of-bounds access in the parallel-mode std::search; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-f782-m5pv-6vp6",
		Reason: "libstdc++-dev CVE-2026-115455: stack overflow in std::bitset; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-h663-c475-3g4x",
		Reason: "libstdc++-dev CVE-2026-115455: stack overflow in std::bitset; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qxp8-4hmm-cqv6",
		Reason: "libstdc++-dev CVE-2026-102010: use-after-free in binary heap erase_if; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rqrp-c3wh-w9j3",
		Reason: "libstdc++-dev CVE-2026-102010: use-after-free in binary heap erase_if; no fixed Wolfi version, and only the devcontainer toolchain uses it on the repository's own code, accepted until a fixed Wolfi version clears OSV",
	},
	// glibc advisories filed December 2026 against every Wolfi glibc 2.44
	// build; upstream fixes are on the 2.44 branch, but Chainguard has them at
	// "detection" with no fixed package as of 2026-12-17. They apply to
	// glibc-2.44, glibc-2.44-locale-posix, ld-linux-2.44, libcrypt1-2.44,
	// posix-libc-utils-bin-2.44 and glibc-2.44-dev,
	// in minimos and the devcontainer alike. Remove these when a fixed Wolfi
	// glibc-2.44 clears OSV, bumping the -2.44 pins to it.
	{
		ID:     "CGA-3mq6-g5f6-whmq",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4g5q-gj44-jm36",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4qj5-j8j3-9c2g",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-6295-8mp3-2ph5",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-64p7-gmc2-jx23",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7c8p-rv38-69hv",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7w7q-xf6q-mjj8",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-86f9-qg4m-4rrj",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-8c6w-8cj9-qfq4",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-gjwx-wvrq-v72q",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-h49h-6w36-8c5v",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xqx3-vcv6-64j6",
		Reason: "glibc CVE-2026-136270: OUTPUT_CHARSET passed to AT_SECURE programs, a local privilege escalation through setuid binaries; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-55g5-jww6-m2rh",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-6m32-3xmq-q2fw",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7pq9-j7m8-x7mp",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-8w8c-h2fm-635f",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-g897-4g3h-rh7g",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-gr8q-wr4v-5672",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-h638-88cj-g268",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mx57-2j7q-2rhp",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qr4r-229h-87g5",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rhxr-pv93-f87r",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-wp63-7vp7-jj59",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xhm5-5mwj-gpg9",
		Reason: "glibc CVE-2026-145112: double free in regcomp/regexec after an allocation failure; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-fr9g-54qc-v6cm",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-grh7-hggf-fg23",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j2fc-7pmf-m8vx",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j64w-28qq-8v39",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-m62m-76qq-qxqh",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-p464-p4c3-v3r6",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-q5f8-h633-w9r7",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qfwc-mfmm-3x26",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qhpf-j4c6-m43f",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-w692-fvpv-j2jv",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-wvhq-xg69-2j9q",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xmhc-x696-2775",
		Reason: "glibc CVE-2026-146837: catopen directory traversal through LANG; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3ghq-8vq7-fwv6",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3h9x-hx5c-jhg5",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-6m5h-m6w6-j24w",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-6mfj-vqw4-fx6h",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7rj9-2mvj-cr44",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-8hhh-23wj-5gmr",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-cx65-52gj-m8jc",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-g2q6-2ph5-gw39",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hjh2-8qv2-rmhw",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j53x-9jvq-8454",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-pr6j-mc73-xr98",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qx2m-2r5m-w892",
		Reason: "glibc CVE-2026-146838: wcrtomb/wcsrtombs overflow with the CP1255 charset, used only by yi_US; no fixed Wolfi glibc 2.44 build yet, accepted until a fixed Wolfi version clears OSV",
	},
	// binutils advisories with no fixed version. Wolfi's 2.47-r2 is its newest
	// build. The devcontainer runs binutils only on objects its own build
	// produced, never on untrusted files. Remove these when Chainguard marks
	// them fixed.
	{
		ID:     "CGA-9gj8-gjxv-82qf",
		Reason: "binutils CVE-2026-6844: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-fp47-6j6h-hj89",
		Reason: "binutils CVE-2026-6844: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-g89r-r3vh-pg54",
		Reason: "binutils CVE-2026-6845: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vm64-rhrg-jq27",
		Reason: "binutils CVE-2026-6845: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3x96-2xqq-vjp6",
		Reason: "binutils CVE-2026-90801: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9rcc-j9xg-72hj",
		Reason: "binutils CVE-2026-90801: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-52cx-9f2g-9fj3",
		Reason: "binutils CVE-2026-90802: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-fw29-622p-rcr2",
		Reason: "binutils CVE-2026-90802: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9c6v-m8x8-j3fw",
		Reason: "binutils CVE-2026-90803: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rfj3-3xpp-75fh",
		Reason: "binutils CVE-2026-90803: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-5gv6-97hw-c99g",
		Reason: "binutils CVE-2026-90804: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mxhv-p599-37pj",
		Reason: "binutils CVE-2026-90804: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7cxq-52mv-wf27",
		Reason: "binutils CVE-2026-90828: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-m742-4p9j-3f58",
		Reason: "binutils CVE-2026-90828: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-59px-82vq-wxf5",
		Reason: "binutils CVE-2026-90829: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-fxmw-q594-mwr3",
		Reason: "binutils CVE-2026-90829: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-654r-h3j3-cp6j",
		Reason: "binutils CVE-2026-90830: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-793r-8w27-7cpx",
		Reason: "binutils CVE-2026-90830: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-2v63-758j-xjm7",
		Reason: "binutils CVE-2026-90831: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qpvq-hw46-jg8f",
		Reason: "binutils CVE-2026-90831: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-84q2-7229-4h7w",
		Reason: "binutils CVE-2026-91779: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rqgg-6xvr-c6q9",
		Reason: "binutils CVE-2026-91779: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3gg8-98rw-pxh5",
		Reason: "binutils CVE-2026-91780: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rcxm-9cq6-m5fx",
		Reason: "binutils CVE-2026-91780: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-2wfw-w4p7-55x5",
		Reason: "binutils CVE-2026-91781: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4pq8-rj3p-hwfh",
		Reason: "binutils CVE-2026-91781: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-59hv-jrxx-977f",
		Reason: "binutils CVE-2026-91782: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-r4h9-8rmm-9h9q",
		Reason: "binutils CVE-2026-91782: no fixed Wolfi version; the devcontainer only runs binutils on its own build outputs, accepted until a fixed Wolfi version clears OSV",
	},
	// GNU tar's advisories, filed again against gnutar-rmt, the remote tape
	// server that comes with it. gnutar's own entries are above; nothing in
	// the devcontainer runs rmt.
	{
		ID:     "CGA-hw3x-x556-3rqr",
		Reason: "gnutar-rmt CVE-2026-18477: no fixed Wolfi version; rmt is installed with GNU tar and never run, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vqm8-jx54-c2cp",
		Reason: "gnutar-rmt CVE-2026-18477: no fixed Wolfi version; rmt is installed with GNU tar and never run, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-f98f-wjrv-6qj4",
		Reason: "gnutar-rmt CVE-2026-18508: no fixed Wolfi version; rmt is installed with GNU tar and never run, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-r254-q9vp-5wqf",
		Reason: "gnutar-rmt CVE-2026-18508: no fixed Wolfi version; rmt is installed with GNU tar and never run, accepted until a fixed Wolfi version clears OSV",
	},
	// python-3.13 advisories with no fixed version, in Wolfi's newest build.
	// The devcontainer's python3 runs only check.py and doctor.py; Buck2's
	// Python toolchain downloads its own interpreter.
	{
		ID:     "CGA-8fx3-25f8-fh5x",
		Reason: "python-3.13 CVE-2025-15367: no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-ffmr-pm2v-8xqw",
		Reason: "python-3.13 CVE-2025-15367: no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4jf6-rmh4-vqjj",
		Reason: "python-3.13 CVE-2026-103995: no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vq33-cv22-hgvv",
		Reason: "python-3.13 CVE-2026-103995: no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	// Wolfi stopped publishing podman-6.0 after 6.0.2-r2, the build the
	// devcontainer pins. These advisories are Go standard library and
	// module findings in its binaries: some are fixed in later builds that
	// only Chainguard's own repository has, the rest have no fix yet.
	// The devcontainer only runs podman to start the repository's own
	// test images, in CI's privileged job container.
	{
		ID:     "CGA-2mfc-xg87-22pg",
		Reason: "podman-6.0 CVE-2026-116587: fixed in 6.0.2-r15, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-36mh-p5xf-h7j3",
		Reason: "podman-6.0 CVE-2026-116587: fixed in 6.0.2-r15, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rjpf-9q27-7qrp",
		Reason: "podman-6.0 CVE-2026-116587: fixed in 6.0.2-r15, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-w9wh-33qf-xpjr",
		Reason: "podman-6.0 CVE-2026-116587: fixed in 6.0.2-r15, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9p94-3xx8-82gg",
		Reason: "podman-6.0 CVE-2026-17106: fixed in 6.0.2-r4, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-c9v4-xxw2-qrxf",
		Reason: "podman-6.0 CVE-2026-17106: fixed in 6.0.2-r4, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-r6jc-9x73-82gh",
		Reason: "podman-6.0 CVE-2026-17106: fixed in 6.0.2-r4, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vjf3-rgx5-jwmg",
		Reason: "podman-6.0 CVE-2026-17106: fixed in 6.0.2-r4, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-45c8-48hf-g288",
		Reason: "podman-6.0 CVE-2026-56855: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-776j-g447-pvf5",
		Reason: "podman-6.0 CVE-2026-56855: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-pggx-j9hj-99gh",
		Reason: "podman-6.0 CVE-2026-56855: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rx76-v667-fw36",
		Reason: "podman-6.0 CVE-2026-56855: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-48vp-wm6v-26mc",
		Reason: "podman-6.0 CVE-2026-61711: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-55hx-246h-27pp",
		Reason: "podman-6.0 CVE-2026-61711: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hh3j-4vxv-9fgj",
		Reason: "podman-6.0 CVE-2026-61711: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jqp6-xx8w-377w",
		Reason: "podman-6.0 CVE-2026-61711: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-79gx-ggc8-mhjx",
		Reason: "podman-6.0 CVE-2026-61712: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jh5h-gvj7-3cr8",
		Reason: "podman-6.0 CVE-2026-61712: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-m69p-xfhj-6x38",
		Reason: "podman-6.0 CVE-2026-61712: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-w3hf-j2gm-mjm7",
		Reason: "podman-6.0 CVE-2026-61712: fixed in 6.0.2-r5, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-5jrw-2jpj-6mfp",
		Reason: "podman-6.0 CVE-2026-78659: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rrx2-h6rf-gvm5",
		Reason: "podman-6.0 CVE-2026-78659: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rwm8-r7pq-gpfr",
		Reason: "podman-6.0 CVE-2026-78659: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-v6gj-6rhr-2jqq",
		Reason: "podman-6.0 CVE-2026-78659: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4748-73j9-v763",
		Reason: "podman-6.0 CVE-2026-78662: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-c644-m44r-r6pg",
		Reason: "podman-6.0 CVE-2026-78662: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-cxj7-vxr3-rhx3",
		Reason: "podman-6.0 CVE-2026-78662: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vg58-cwhm-7wvx",
		Reason: "podman-6.0 CVE-2026-78662: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3f38-hm8c-jwx3",
		Reason: "podman-6.0 CVE-2026-78663: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-66j6-85jc-h6m5",
		Reason: "podman-6.0 CVE-2026-78663: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-8rv7-hj3m-95q6",
		Reason: "podman-6.0 CVE-2026-78663: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-h2m8-q6gf-5wr5",
		Reason: "podman-6.0 CVE-2026-78663: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-25qr-5pr6-rwmr",
		Reason: "podman-6.0 CVE-2026-78669: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3gc6-wrc2-v4f4",
		Reason: "podman-6.0 CVE-2026-78669: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9gm4-9wcf-rj3j",
		Reason: "podman-6.0 CVE-2026-78669: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hcgq-8ww6-7535",
		Reason: "podman-6.0 CVE-2026-78669: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-277w-j353-fxfw",
		Reason: "podman-6.0 CVE-2026-81870: fixed in 6.0.2-r9, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hhrv-g8r3-2q4f",
		Reason: "podman-6.0 CVE-2026-81870: fixed in 6.0.2-r9, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-pg7w-m2h9-mxpj",
		Reason: "podman-6.0 CVE-2026-81870: fixed in 6.0.2-r9, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-rjr3-vvhh-f58g",
		Reason: "podman-6.0 CVE-2026-81870: fixed in 6.0.2-r9, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3x28-3gxf-gq7p",
		Reason: "podman-6.0 CVE-2026-84303: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j8pp-x8v5-93cq",
		Reason: "podman-6.0 CVE-2026-84303: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jp99-wh7x-g5mv",
		Reason: "podman-6.0 CVE-2026-84303: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vm22-3r25-439v",
		Reason: "podman-6.0 CVE-2026-84303: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-cg88-pgqw-76hv",
		Reason: "podman-6.0 CVE-2026-84304: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j3v4-v6fq-q2rw",
		Reason: "podman-6.0 CVE-2026-84304: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mjmp-jrw6-ff8r",
		Reason: "podman-6.0 CVE-2026-84304: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-vqc8-9jp5-h2rc",
		Reason: "podman-6.0 CVE-2026-84304: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-3436-f7j9-hw6f",
		Reason: "podman-6.0 CVE-2026-84445: fixed in 6.0.2-r8, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-5j34-hj83-82p7",
		Reason: "podman-6.0 CVE-2026-84445: fixed in 6.0.2-r8, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-x5qj-5c35-fw44",
		Reason: "podman-6.0 CVE-2026-84445: fixed in 6.0.2-r8, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xxrx-wvm9-52xx",
		Reason: "podman-6.0 CVE-2026-84445: fixed in 6.0.2-r8, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-5h5r-mwg5-m25q",
		Reason: "podman-6.0 CVE-2026-85747: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9vch-cfwq-f5hx",
		Reason: "podman-6.0 CVE-2026-85747: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9x6j-hmq9-m7mp",
		Reason: "podman-6.0 CVE-2026-85747: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-r4pc-m9q9-q6gw",
		Reason: "podman-6.0 CVE-2026-85747: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-2h3r-f4vx-3cpq",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9494-pm5r-23pj",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-f5cv-w5w6-gw9v",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-grqp-px63-ghpx",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-mxfj-hfh4-h97q",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-p6xq-2782-cc36",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qh23-76mw-6p2g",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xvmf-m3pv-mpqf",
		Reason: "podman-6.0 CVE-2026-94603: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-2438-f3jm-2w85",
		Reason: "podman-6.0 CVE-2026-97032: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9cpw-9m22-4869",
		Reason: "podman-6.0 CVE-2026-97032: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-fvxc-c4pf-88fx",
		Reason: "podman-6.0 CVE-2026-97032: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-j565-9vxm-4v2q",
		Reason: "podman-6.0 CVE-2026-97032: fixed in 6.0.2-r11, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7w4v-rw3h-v76w",
		Reason: "podman-6.0 GO-2026-5932: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-jrw4-rx6f-rx45",
		Reason: "podman-6.0 GO-2026-5932: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qhvx-w39h-jh8j",
		Reason: "podman-6.0 GO-2026-5932: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-r8jc-34mg-jc52",
		Reason: "podman-6.0 GO-2026-5932: no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	// CVE-2026-116591 (GO-2026-6865) makes the zstd decoder of
	// klauspost/compress before 1.20.2 panic on a crafted two-block frame.
	// containerd-2 and ctr-2 have the fix in 2.4.2-r6, but Wolfi publishes
	// no podman-6.0 build after 6.0.2-r2 (see above), and the
	// devcontainer's podman only unpacks the repository's own test images.
	{
		ID:     "CGA-7xfw-8v5q-4gfm",
		Reason: "podman-6.0 CVE-2026-116591: zstd decoder panic on a crafted frame, no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-c6xg-4pp6-xf55",
		Reason: "podman-6.0 CVE-2026-116591: zstd decoder panic on a crafted frame, no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hrw7-cc4g-x4q4",
		Reason: "podman-6.0 CVE-2026-116591: zstd decoder panic on a crafted frame, no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-wx22-5x9w-g8gw",
		Reason: "podman-6.0 CVE-2026-116591: zstd decoder panic on a crafted frame, no fixed Wolfi version; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	// CVE-2026-116566 lets python-3.13's socket.getaddrinfo() accept null
	// bytes in its host and port, which truncate them. Wolfi's newest build
	// has no fix, and the devcontainer's python3 runs only the repository's
	// own scripts, as above.
	{
		ID:     "CGA-4g47-3qx8-cxg6",
		Reason: "python-3.13 CVE-2026-116566: no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-v6xf-4jgm-wmg5",
		Reason: "python-3.13 CVE-2026-116566: no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	// Two more against podman-6.0, in Go modules it links: opentelemetry-go's
	// attribute length limit can be exceeded with U+FFFD runes
	// (CVE-2026-128085), and HashiCorp cap's JWT validation accepts
	// non-canonical claim names (CVE-2026-19194). Chainguard marks both fixed
	// in 6.0.2-r17, which Wolfi has not published: 6.0.2-r2 is still its
	// newest build. The devcontainer's podman exports no telemetry and
	// validates no JWTs; it only starts the repository's own test images.
	{
		ID:     "CGA-h43v-2r6c-7q2h",
		Reason: "podman-6.0 CVE-2026-128085: opentelemetry-go attribute length limit bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-v2h7-5hv9-w2wh",
		Reason: "podman-6.0 CVE-2026-128085: opentelemetry-go attribute length limit bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-v6w9-c6pw-q9vc",
		Reason: "podman-6.0 CVE-2026-128085: opentelemetry-go attribute length limit bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-xv9w-x87g-jq3h",
		Reason: "podman-6.0 CVE-2026-128085: opentelemetry-go attribute length limit bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-2f64-cg7p-vw2g",
		Reason: "podman-6.0 CVE-2026-19194: HashiCorp cap JWT claims validation bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-8m8w-xrcg-qjpp",
		Reason: "podman-6.0 CVE-2026-19194: HashiCorp cap JWT claims validation bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-fvqg-m74q-jqx5",
		Reason: "podman-6.0 CVE-2026-19194: HashiCorp cap JWT claims validation bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-hcvp-j8hh-4f64",
		Reason: "podman-6.0 CVE-2026-19194: HashiCorp cap JWT claims validation bypass, fixed in 6.0.2-r17, which Wolfi hasn't published; podman only starts the repository's own test images in CI's devcontainer, accepted until a fixed Wolfi version clears OSV",
	},
	// Five standard-library flaws in python-3.13 with no fixed Wolfi version;
	// the newest build, 3.13.18_git20261130-r0, is as affected as the pinned
	// one. They are in imaplib's STARTTLS, the tarfile and zipfile command
	// lines, http.cookiejar, http.cookies and ssl.get_server_certificate.
	// The devcontainer's python3 runs the repository's own scripts, which
	// read no mail, keep no cookie jar, fetch no certificates and unpack
	// archives through Buck, not `python -m tarfile`.
	{
		ID:     "CGA-678p-h9gh-7xcv",
		Reason: "python-3.13 CVE-2026-115559: imaplib STARTTLS trusts plaintext buffered before the handshake, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-qrpq-cwgx-rfpf",
		Reason: "python-3.13 CVE-2026-115559: imaplib STARTTLS trusts plaintext buffered before the handshake, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-67jv-vvcr-54qc",
		Reason: "python-3.13 CVE-2026-115791: the tarfile and zipfile command lines can run a script they just unpacked, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-h3rx-v27j-c92q",
		Reason: "python-3.13 CVE-2026-115791: the tarfile and zipfile command lines can run a script they just unpacked, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-5xv8-4crc-8232",
		Reason: "python-3.13 CVE-2026-124249: http.cookiejar lets an expired Set-Cookie delete another domain's cookie, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-6gxp-ww84-w3cr",
		Reason: "python-3.13 CVE-2026-124249: http.cookiejar lets an expired Set-Cookie delete another domain's cookie, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-4fw4-q3j2-6pww",
		Reason: "python-3.13 CVE-2026-16052: http.cookies.Morsel passes semicolons through attribute values, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-7wc6-c3j6-h5qv",
		Reason: "python-3.13 CVE-2026-16052: http.cookies.Morsel passes semicolons through attribute values, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-9435-693g-hxg6",
		Reason: "python-3.13 CVE-2026-19552: ssl.get_server_certificate with ca_certs does not check the host name, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
	{
		ID:     "CGA-gj52-p5x2-8fmc",
		Reason: "python-3.13 CVE-2026-19552: ssl.get_server_certificate with ca_certs does not check the host name, no fixed Wolfi version; the devcontainer runs only the repository's own scripts with it, accepted until a fixed Wolfi version clears OSV",
	},
}

// exceptionSets binds each ecosystem's exception list to the subject kind it
// applies to. An advisory is only excepted for the ecosystem that declared it,
// so an npm entry can never silence the same advisory ID for a crate.
var exceptionSets = []struct {
	Kind  subjectKind
	Label string
	Items []exception
}{
	{Kind: genericSubject, Label: "generic", Items: genericExceptions},
	{Kind: rustSubject, Label: "Rust", Items: rustExceptions},
	{Kind: npmSubject, Label: "npm", Items: npmExceptions},
	{Kind: wolfiSubject, Label: "Wolfi", Items: wolfiExceptions},
	{Kind: nugetSubject, Label: "NuGet", Items: nugetExceptions},
}

func exceptionsFor(kind subjectKind) []exception {
	for _, set := range exceptionSets {
		if set.Kind == kind {
			return set.Items
		}
	}
	return nil
}

func validateGitURL(raw string) error {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Host == "" {
		return fmt.Errorf("invalid upstream URL %q: expected an absolute https URL", raw)
	}
	return nil
}
