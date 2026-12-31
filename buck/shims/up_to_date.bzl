# SPDX-FileCopyrightText: © 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

# A check that a checked-in file is still what it was copied or generated from.
#
# It is a validation rather than a test: Buck runs it in every build that
# reaches the target, and fails the build with the message, whatever was asked
# for. Add the target to the `deps` of the library built from the file, which
# puts it in the graph of everything that uses the library. C++ rules take
# nothing from a dep without C++ providers, so no compile or link changes.

def _up_to_date_check_impl(ctx: AnalysisContext) -> list[Provider]:
    if not ctx.attrs._enabled:
        return [DefaultInfo()]

    label = ctx.attrs.expected.label
    name = str(label.raw_target())
    if label.sub_target:
        name += "".join(["[{}]".format(sub) for sub in label.sub_target])

    report = ctx.actions.declare_output("report.json")
    ctx.actions.run(
        cmd_args(
            ctx.attrs._up_to_date[RunInfo],
            report.as_output(),
            ctx.attrs.checked_in,
            ctx.attrs.expected[DefaultInfo].default_outputs[0],
            name,
        ),
        category = "up_to_date_check",
    )
    return [
        DefaultInfo(default_output = report),
        ValidationInfo(validations = [
            ValidationSpec(name = "up-to-date", validation_result = report),
        ]),
    ]

up_to_date_check = rule(
    impl = _up_to_date_check_impl,
    attrs = {
        "checked_in": attrs.source(),
        "expected": attrs.dep(),
        # Not on Windows, where a generator's output may be in another encoding
        # or have other path separators. The other platforms check the same file.
        "_enabled": attrs.default_only(attrs.bool(default = select({
            "config//os:windows": False,
            "DEFAULT": True,
        }))),
        "_up_to_date": attrs.default_only(attrs.exec_dep(
            default = "root//buck/tools/up-to-date:up-to-date",
            providers = [RunInfo],
        )),
    },
)
