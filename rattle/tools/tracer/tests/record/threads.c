// Copyright 2026 Anthropic PBC
// SPDX-License-Identifier: Apache-2.0

// Seven threads: the first starts two, each of which starts two more. Every thread writes a line
// of its own to descriptor 1, and the first writes `done` last.
#include <pthread.h>
#include <unistd.h>

static void put(const char *line, int bytes) {
  if (write(1, line, bytes) != bytes) _exit(1);
}

static void *last(void *line) {
  put(line, 3);
  return 0;
}

// `lines` holds this thread's line and then one for each thread that it starts.
static void *middle(void *lines) {
  pthread_t first, second;
  char *line = lines;
  if (pthread_create(&first, 0, last, line + 3)) _exit(2);
  if (pthread_create(&second, 0, last, line + 6)) _exit(2);
  put(line, 3);
  pthread_join(first, 0);
  pthread_join(second, 0);
  return 0;
}

int main(void) {
  pthread_t first, second;
  if (pthread_create(&first, 0, middle, "a0\na1\na2\n")) _exit(2);
  if (pthread_create(&second, 0, middle, "b0\nb1\nb2\n")) _exit(2);
  pthread_join(first, 0);
  pthread_join(second, 0);
  put("done\n", 5);
  return 0;
}
