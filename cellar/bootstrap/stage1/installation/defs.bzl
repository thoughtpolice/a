# SPDX-FileCopyrightText: 2026 Austin Seipp
# SPDX-License-Identifier: Apache-2.0

def c_strings(name, values):
    """Declare a NULL-terminated C array of string constants."""
    return "static const char *const {}[] = {{{}}};".format(
        name,
        ", ".join([json.encode(value) for value in values] + ["NULL"]),
    )
