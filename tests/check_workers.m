// Standalone macOS regression harness. No editor, windows, project, or playback.
// Pass an audio file with a known nonempty track, and a private socket path.
#import "../app/native/bridge.m"
#include <assert.h>

static int request(const char *path) {
    struct sockaddr_un addr;
    assert(address(&addr, (Bytes)path, strlen(path)));
    int s = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(s >= 0 && connect(s, (struct sockaddr *)&addr, sizeof addr) == 0);
    assert(write(s, "check", 6) == 6);
    return s;
}

int main(int argc, const char **argv) { @autoreleasepool {
    assert(argc == 3);
    alarm(30);
    assert(bl_listen((Bytes)argv[2], strlen(argv[2])) == 1);
    uint8_t data[32];
    for (int i = 0; i < 64; ++i) {
        int client = request(argv[2]);
        int64_t first = bl_ask(data, sizeof data);
        assert(first >= 0 && bl_waiting(first >> 32));
        close(client);
        assert(bl_ask(data, sizeof data) == -1);
        int other = request(argv[2]);
        int64_t second = bl_ask(data, sizeof data);
        assert(second >= 0 && second >> 32 != first >> 32);
        assert(!bl_waiting(first >> 32));
        assert(bl_waiting(second >> 32));
        bl_reply(second >> 32, (Bytes)"0done", 5);
        assert(read(other, data, sizeof data) == 5 && !memcmp(data, "0done", 5));
        close(other);
    }
    bl_unlisten();
    puts("64 disconnected requests retired without reusing a pending reply slot");
    int decodes[96];
    for (int i = 0; i < 96; ++i) {
        decodes[i] = bl_decode((Bytes)argv[1], strlen(argv[1]));
        assert(decodes[i] >= 0);
    }
    assert(media_queue(true).maxConcurrentOperationCount == 4);
    assert(media_queue(false).maxConcurrentOperationCount == 2);
    assert(media_queue(true) != media_queue(false));
    for (int i = 0; i < 96; ++i) {
        while (bl_task_poll(decodes[i]) == -1) usleep(1000);
        assert(bl_task_poll(decodes[i]) > 0);
        float sample[2];
        bl_task_sound(decodes[i], sample, 2);
    }
    puts("96 audio reads completed");
    return 0;
} }
