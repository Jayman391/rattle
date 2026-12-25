/* Copyright 2026 Anthropic PBC */
/* SPDX-License-Identifier: Apache-2.0 */
#include <unistd.h>

int main(void) {
  return write(1, "hello\n", 6) == 6 ? 0 : 1;
}
