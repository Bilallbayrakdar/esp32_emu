#include "SimBridge.h"

#include <arpa/inet.h>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

namespace sim_bridge {
namespace {

int gListenFd = -1;
int gClientFd = -1;
bool gInitialized = false;
std::string gRxBuf;
std::mutex gBridgeMu;
std::vector<uint8_t> gLastPacket;
std::vector<uint8_t> gTxBuf;
size_t gTxOff = 0;
bool gPendingLatest = false;

#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0
#endif

void setNonBlocking(int fd) {
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

void closeClientLocked() {
  if (gClientFd >= 0) {
    close(gClientFd);
    gClientFd = -1;
  }
  gRxBuf.clear();
  gTxBuf.clear();
  gTxOff = 0;
  gPendingLatest = false;
}

void flushTxLocked() {
  while (gClientFd >= 0) {
    if (gTxOff >= gTxBuf.size()) {
      gTxBuf.clear();
      gTxOff = 0;
      if (gPendingLatest && !gLastPacket.empty()) {
        gTxBuf = gLastPacket;
        gTxOff = 0;
        gPendingLatest = false;
      } else {
        break;
      }
    }
    ssize_t n = send(gClientFd, gTxBuf.data() + gTxOff, gTxBuf.size() - gTxOff, MSG_NOSIGNAL);
    if (n > 0) {
      gTxOff += static_cast<size_t>(n);
    } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
      break;
    } else {
      closeClientLocked();
      break;
    }
  }
}

void ensureInit() {
  if (gInitialized) return;
  gInitialized = true;
  const char *env = std::getenv("CROSSPOINT_SIM_BRIDGE_PORT");
  if (!env || !*env) return;
  int port = std::atoi(env);
  if (port <= 0 || port > 65535) return;

  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0) return;
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(static_cast<uint16_t>(port));
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (bind(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) < 0 || listen(fd, 2) < 0) {
    close(fd);
    return;
  }
  setNonBlocking(fd);
  gListenFd = fd;
  std::fprintf(stderr, "[BRIDGE] Listening on 127.0.0.1:%d\n", port);
}

void acceptIfPendingLocked() {
  if (gListenFd < 0) return;
  int cfd = accept(gListenFd, nullptr, nullptr);
  if (cfd < 0) return;
  closeClientLocked();
  int one = 1;
  int sndBuf = 1024 * 1024;
  setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  setsockopt(cfd, SOL_SOCKET, SO_SNDBUF, &sndBuf, sizeof(sndBuf));
#ifdef SO_NOSIGPIPE
  setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
  setNonBlocking(cfd);
  gClientFd = cfd;
  if (!gLastPacket.empty()) {
    gPendingLatest = true;
    flushTxLocked();
  }
}

} // namespace

bool active() {
  ensureInit();
  return gListenFd >= 0;
}

void pushFrame(const uint32_t *argb, int physW, int physH, int orientation) {
  if (!active()) return;
  const bool portrait = (orientation == 0 || orientation == 2);
  const int outW = portrait ? physH : physW;
  const int outH = portrait ? physW : physH;
  const size_t pixCount = static_cast<size_t>(outW) * static_cast<size_t>(outH);

  std::vector<uint8_t> pkt(8 + pixCount);
  pkt[0] = 'C'; pkt[1] = 'P'; pkt[2] = 'F'; pkt[3] = 'R';
  pkt[4] = static_cast<uint8_t>(outW & 0xFF);
  pkt[5] = static_cast<uint8_t>((outW >> 8) & 0xFF);
  pkt[6] = static_cast<uint8_t>(outH & 0xFF);
  pkt[7] = static_cast<uint8_t>((outH >> 8) & 0xFF);
  uint8_t *dst = pkt.data() + 8;

  for (int y = 0; y < outH; ++y) {
    for (int x = 0; x < outW; ++x) {
      int sx = x, sy = y;
      if (orientation == 0) {
        sx = y;
        sy = physH - 1 - x;
      } else if (orientation == 2) {
        sx = physW - 1 - y;
        sy = x;
      } else if (orientation == 1) {
        sx = physW - 1 - x;
        sy = physH - 1 - y;
      }
      dst[y * outW + x] = static_cast<uint8_t>(argb[sy * physW + sx] & 0xFF);
    }
  }

  std::lock_guard<std::mutex> lock(gBridgeMu);
  gLastPacket = std::move(pkt);
  acceptIfPendingLocked();
  if (gClientFd >= 0) {
    gPendingLatest = true;
    flushTxLocked();
  }
}

void pollCommands(const std::function<void(const std::string &)> &cb) {
  if (!active()) return;
  std::vector<std::string> lines;
  {
    std::lock_guard<std::mutex> lock(gBridgeMu);
    acceptIfPendingLocked();
    if (gClientFd < 0) return;

    flushTxLocked();
    if (gClientFd < 0) return;

    bool eof = false;
    char tmp[512];
    for (;;) {
      ssize_t n = recv(gClientFd, tmp, sizeof(tmp), 0);
      if (n > 0) {
        gRxBuf.append(tmp, static_cast<size_t>(n));
      } else if (n == 0) {
        eof = true;
        break;
      } else {
        if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) eof = true;
        break;
      }
    }

    size_t pos;
    while ((pos = gRxBuf.find('\n')) != std::string::npos) {
      std::string line = gRxBuf.substr(0, pos);
      gRxBuf.erase(0, pos + 1);
      if (!line.empty() && line.back() == '\r') line.pop_back();
      if (!line.empty()) lines.push_back(std::move(line));
    }

    if (eof) closeClientLocked();
  }
  for (const auto &line : lines) cb(line);
}

} // namespace sim_bridge
