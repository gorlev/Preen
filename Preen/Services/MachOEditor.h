// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace preen {

/// Small in-place editor for the load commands of a thin or fat Mach-O file.
///
/// Every change is applied to every architecture slice. New or longer load
/// commands are placed in the padding between the load commands and the first
/// section, so no section moves; when a slice has too little padding the edit
/// fails and the file is left untouched (nothing is written until Save()).
/// Code signatures are not updated: the file has to be re-signed afterwards.
class MachOEditor {
public:
    enum class Error {
        None,
        Read,       ///< the file could not be read
        Write,      ///< the file could not be written
        NotMachO,   ///< not a Mach-O (or an unsupported big-endian one)
        Malformed,  ///< load commands point outside the file
        NoSpace,    ///< not enough padding for the new load commands
    };

    /// Reads the file. Fails for files that are not Mach-O.
    bool Load(const std::string& path, Error& error);
    /// Writes the edited bytes back to the file loaded with Load().
    bool Save(Error& error);

    /// True when at least one slice is an ARM slice (armv7, arm64, arm64e,
    /// arm64_32), i.e. the file can run on an iOS / tvOS device.
    bool HasDeviceSlice() const;
    /// MH_EXECUTE, MH_DYLIB, ... of the first slice.
    uint32_t FileType() const;

    /// Paths of all dylib load commands (any slice, without duplicates).
    /// With `requiredOnly`, without the ones that may be missing (weak).
    std::vector<std::string> DylibPaths(bool requiredOnly = false) const;

    /// Adds an LC_LOAD_DYLIB (or LC_LOAD_WEAK_DYLIB) command. An existing
    /// command for the same path is switched to the requested kind instead.
    bool AddDylib(const std::string& path, bool weak, Error& error);
    /// Adds an LC_RPATH command unless the same path is already present.
    bool AddRpath(const std::string& path, Error& error);
    /// Rewrites every dylib command that loads `oldPath` so it loads `newPath`
    /// (keeping its kind and versions). Sets `changed` when anything matched.
    bool ChangeDylib(const std::string& oldPath, const std::string& newPath,
                     bool& changed, Error& error);

private:
    struct Slice {
        size_t offset = 0;
        size_t size = 0;
    };
    struct Header {
        bool is64 = false;
        uint32_t headerSize = 0;
        uint32_t ncmds = 0;
        uint32_t sizeofcmds = 0;
        uint32_t cputype = 0;
        uint32_t filetype = 0;
    };
    using Command = std::vector<uint8_t>;
    struct PendingSlice {
        size_t index;
        std::vector<Command> commands;
    };

    bool ReadHeader(const Slice& slice, Header& header) const;
    bool ReadCommands(const Slice& slice, const Header& header,
                      std::vector<Command>& commands) const;
    /// Lowest file offset of section / segment data, i.e. where the load
    /// command area must end.
    size_t CommandAreaLimit(const Slice& slice, const std::vector<Command>& commands) const;
    bool WriteCommands(const Slice& slice, const Header& header,
                       const std::vector<Command>& commands, Error& error);
    bool Commit(const std::vector<PendingSlice>& pending, Error& error);

    static bool IsDylibCommand(uint32_t cmd);
    static std::string CommandString(const Command& command, uint32_t offsetField);
    static Command MakeDylibCommand(uint32_t cmd, const std::string& path, bool is64,
                                    uint32_t timestamp, uint32_t current, uint32_t compat);
    static Command MakeRpathCommand(const std::string& path, bool is64);

    std::string m_path;
    std::vector<uint8_t> m_data;
    std::vector<Slice> m_slices;
};

} // namespace preen
