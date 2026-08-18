//! GPU buffer abstraction, mirroring `opengl/buffer.zig`.
//!
//! STUB: no VkBuffer is allocated and `sync` discards the data. A real
//! implementation would use host-visible (or staged) VkBuffers sized
//! with the same grow-by-2x policy as the GL/Metal backends, one set
//! per frame-in-flight (which the generic renderer's FrameState/swap
//! chain design already provides for free).
const std = @import("std");

const vk = @import("vk.zig");

const log = std.log.scoped(.vulkan);

/// Options for initializing a buffer.
pub const Options = struct {
    /// Intended usage; maps to VkBufferUsageFlags.
    usage: Usage = .vertex,

    pub const Usage = enum {
        vertex,
        uniform,
        storage,
    };
};

pub fn Buffer(comptime T: type) type {
    return struct {
        const Self = @This();

        /// Placeholder for the underlying VkBuffer. This is the value
        /// passed into `RenderPass.Step.uniforms` / `.buffers` by
        /// generic.zig (as `.buffer` on this wrapper), so its type is
        /// shared across all `Buffer(T)` instantiations.
        buffer: vk.BufferHandle,

        /// Options this buffer was allocated with.
        opts: Options,

        /// Current allocated length of the data store,
        /// in number of `T`s (not bytes).
        len: usize,

        /// Initialize a buffer with the given length pre-allocated.
        pub fn init(opts: Options, len: usize) error{}!Self {
            // STUB: real impl: vkCreateBuffer + memory allocation.
            return .{
                .buffer = .{},
                .opts = opts,
                .len = len,
            };
        }

        /// Init the buffer filled with the given data.
        pub fn initFill(opts: Options, data: []const T) error{}!Self {
            // STUB: real impl: allocate + upload (staging copy if
            // device-local).
            return .{
                .buffer = .{},
                .opts = opts,
                .len = data.len,
            };
        }

        pub fn deinit(self: Self) void {
            // STUB: real impl: destroy buffer + free memory.
            _ = self;
        }

        /// Sync new contents to the buffer, growing it if needed.
        pub fn sync(self: *Self, data: []const T) error{}!void {
            // STUB: real impl: map + memcpy (host visible) or staging
            // upload, reallocating at data.len * 2 when out of space,
            // exactly like the GL backend.
            if (data.len > self.len) self.len = data.len * 2;
        }

        /// Like sync but takes data from an array of ArrayLists.
        /// Returns the number of items synced.
        pub fn syncFromArrayLists(
            self: *Self,
            lists: []const std.ArrayListUnmanaged(T),
        ) error{}!usize {
            var total_len: usize = 0;
            for (lists) |list| total_len += list.items.len;
            // STUB: real impl uploads each list contiguously.
            if (total_len > self.len) self.len = total_len * 2;
            return total_len;
        }
    };
}
