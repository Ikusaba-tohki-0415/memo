/* Linux's libdispatch frees a socket's record on one thread while its event thread still reads it when a connection that
   is watched for reading and writing hangs up (EPOLLHUP), so a driver that meets many resets crashes. This epoll_wait
   takes libc's place in the driver and reports the hangup as readable and writable. The next read or write then finds
   the reset, as on any other system. */
#include <errno.h>
#include <signal.h>
#include <sys/epoll.h>
#include <sys/syscall.h>
#include <unistd.h>

int epoll_wait(int epfd, struct epoll_event *events, int room, int timeout) {
  int count = (int)syscall(SYS_epoll_pwait, epfd, events, room, timeout, NULL, _NSIG / 8);
  for (int i = 0; i < count; i++) {
    if (events[i].events & EPOLLHUP) events[i].events = (events[i].events & ~(uint32_t)EPOLLHUP) | EPOLLIN | EPOLLOUT;
  }
  return count;
}
