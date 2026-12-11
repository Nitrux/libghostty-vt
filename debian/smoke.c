// SPDX-License-Identifier: BSD-3-Clause
// Copyright 2026 Nitrux Latinoamericana S.C. <hello@nxos.org>

#include <ghostty/vt.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
    printf("headers %s, library %s\n", GHOSTTY_VT_VERSION, ghostty_version());
    return strcmp(GHOSTTY_VT_VERSION, ghostty_version()) != 0;
}
