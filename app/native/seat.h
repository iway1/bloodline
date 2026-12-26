// The window has one thread and many tabs. Every tab has a seat: a number for what macOS keeps of it, which is its
// socket, its programs, its shell and what was last seen of its library. The editor says whose turn it is, and
// then the calls in here are about that one. Seat 0 is the window's own.
#pragma once
enum { SEATS = 32 };
extern int bl_at;
