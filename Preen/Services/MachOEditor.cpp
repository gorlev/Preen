// SPDX-License-Identifier: GPL-3.0-or-later
#include "MachOEditor.h"

#include <algorithm>
#include <cstring>
#include <fstream>
#include <iterator>
#include <mach-o/fat.h>
#include <mach-o/loader.h>

namespace preen {

namespace {

uint32_t ReadLE32(const uint8_t* p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v; // all supported slices are little-endian, like the host
}

void WriteLE32(uint8_t* p, uint32_t v) { memcpy(p, &v, 4); }

uint32_t ReadBE32(const uint8_t* p) {
    return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | uint32_t(p[3]);
}

uint64_t ReadBE64(const uint8_t* p) {
    return (uint64_t(ReadBE32(p)) << 32) | ReadBE32(p + 4);
}

uint32_t Align(uint32_t value, uint32_t alignment) {
    return (value + alignment - 1) / alignment * alignment;
}

} // namespace

bool MachOEditor::Load(const std::string& path, Error& error) {
    m_path = path;
    m_data.clear();
    m_slices.clear();

    std::ifstream in(path, std::ios::binary);
    if (!in) {
        error = Error::Read;
        return false;
    }
    m_data.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    if (m_data.size() < sizeof(mach_header)) {
        error = Error::NotMachO;
        return false;
    }

    const uint32_t magic = ReadBE32(m_data.data());
    if (magic == FAT_MAGIC || magic == FAT_MAGIC_64) {
        const bool fat64 = (magic == FAT_MAGIC_64);
        const uint32_t count = ReadBE32(m_data.data() + 4);
        const size_t entrySize = fat64 ? sizeof(fat_arch_64) : sizeof(fat_arch);
        if (count == 0 || sizeof(fat_header) + count * entrySize > m_data.size()) {
            error = Error::Malformed;
            return false;
        }
        for (uint32_t i = 0; i < count; i++) {
            const uint8_t* entry = m_data.data() + sizeof(fat_header) + i * entrySize;
            Slice slice;
            if (fat64) {
                slice.offset = size_t(ReadBE64(entry + 8));
                slice.size = size_t(ReadBE64(entry + 16));
            } else {
                slice.offset = ReadBE32(entry + 8);
                slice.size = ReadBE32(entry + 12);
            }
            if (slice.offset + slice.size > m_data.size() || slice.size < sizeof(mach_header)) {
                error = Error::Malformed;
                return false;
            }
            m_slices.push_back(slice);
        }
    } else {
        m_slices.push_back(Slice{0, m_data.size()});
    }

    for (const Slice& slice : m_slices) {
        Header header;
        if (!ReadHeader(slice, header)) {
            error = Error::NotMachO;
            return false;
        }
        std::vector<Command> commands;
        if (!ReadCommands(slice, header, commands)) {
            error = Error::Malformed;
            return false;
        }
    }
    error = Error::None;
    return true;
}

bool MachOEditor::Save(Error& error) {
    std::ofstream out(m_path, std::ios::binary | std::ios::trunc);
    if (!out) {
        error = Error::Write;
        return false;
    }
    out.write(reinterpret_cast<const char*>(m_data.data()), std::streamsize(m_data.size()));
    out.close();
    if (!out) {
        error = Error::Write;
        return false;
    }
    error = Error::None;
    return true;
}

bool MachOEditor::ReadHeader(const Slice& slice, Header& header) const {
    const uint8_t* base = m_data.data() + slice.offset;
    const uint32_t magic = ReadLE32(base);
    if (magic == MH_MAGIC_64) {
        header.is64 = true;
        header.headerSize = sizeof(mach_header_64);
    } else if (magic == MH_MAGIC) {
        header.is64 = false;
        header.headerSize = sizeof(mach_header);
    } else {
        return false; // MH_CIGAM*: big-endian slices never occur on Apple devices
    }
    if (slice.size < header.headerSize) {
        return false;
    }
    const mach_header* mh = reinterpret_cast<const mach_header*>(base);
    header.cputype = uint32_t(mh->cputype);
    header.filetype = mh->filetype;
    header.ncmds = mh->ncmds;
    header.sizeofcmds = mh->sizeofcmds;
    return true;
}

bool MachOEditor::ReadCommands(const Slice& slice, const Header& header,
                               std::vector<Command>& commands) const {
    commands.clear();
    if (size_t(header.headerSize) + header.sizeofcmds > slice.size) {
        return false;
    }
    const uint8_t* p = m_data.data() + slice.offset + header.headerSize;
    const uint8_t* end = p + header.sizeofcmds;
    for (uint32_t i = 0; i < header.ncmds; i++) {
        if (p + sizeof(load_command) > end) {
            return false;
        }
        const uint32_t size = ReadLE32(p + 4);
        if (size < sizeof(load_command) || p + size > end) {
            return false;
        }
        commands.emplace_back(p, p + size);
        p += size;
    }
    return true;
}

size_t MachOEditor::CommandAreaLimit(const Slice& slice,
                                     const std::vector<Command>& commands) const {
    size_t limit = slice.size;
    for (const Command& command : commands) {
        const uint32_t cmd = ReadLE32(command.data());
        if (cmd == LC_SEGMENT_64 && command.size() >= sizeof(segment_command_64)) {
            segment_command_64 seg;
            memcpy(&seg, command.data(), sizeof(seg));
            if (seg.fileoff > 0 && seg.filesize > 0) {
                limit = std::min(limit, size_t(seg.fileoff));
            }
            for (uint32_t s = 0; s < seg.nsects; s++) {
                const size_t at = sizeof(segment_command_64) + s * sizeof(section_64);
                if (at + sizeof(section_64) > command.size()) break;
                section_64 sect;
                memcpy(&sect, command.data() + at, sizeof(sect));
                const uint32_t type = sect.flags & SECTION_TYPE;
                const bool zerofill = (type == S_ZEROFILL || type == S_GB_ZEROFILL ||
                                       type == S_THREAD_LOCAL_ZEROFILL);
                if (!zerofill && sect.offset > 0 && sect.size > 0) {
                    limit = std::min(limit, size_t(sect.offset));
                }
            }
        } else if (cmd == LC_SEGMENT && command.size() >= sizeof(segment_command)) {
            segment_command seg;
            memcpy(&seg, command.data(), sizeof(seg));
            if (seg.fileoff > 0 && seg.filesize > 0) {
                limit = std::min(limit, size_t(seg.fileoff));
            }
            for (uint32_t s = 0; s < seg.nsects; s++) {
                const size_t at = sizeof(segment_command) + s * sizeof(section);
                if (at + sizeof(section) > command.size()) break;
                section sect;
                memcpy(&sect, command.data() + at, sizeof(sect));
                const uint32_t type = sect.flags & SECTION_TYPE;
                const bool zerofill = (type == S_ZEROFILL || type == S_GB_ZEROFILL ||
                                       type == S_THREAD_LOCAL_ZEROFILL);
                if (!zerofill && sect.offset > 0 && sect.size > 0) {
                    limit = std::min(limit, size_t(sect.offset));
                }
            }
        }
    }
    return limit;
}

bool MachOEditor::WriteCommands(const Slice& slice, const Header& header,
                                const std::vector<Command>& commands, Error& error) {
    uint32_t total = 0;
    for (const Command& command : commands) {
        total += uint32_t(command.size());
    }
    // Leave the commands untouched when they would run into section data.
    if (size_t(header.headerSize) + total > CommandAreaLimit(slice, commands)) {
        error = Error::NoSpace;
        return false;
    }
    uint8_t* base = m_data.data() + slice.offset;
    uint8_t* area = base + header.headerSize;
    const uint32_t cleared = std::max(total, header.sizeofcmds);
    memset(area, 0, cleared);
    uint8_t* p = area;
    for (const Command& command : commands) {
        memcpy(p, command.data(), command.size());
        p += command.size();
    }
    mach_header* mh = reinterpret_cast<mach_header*>(base);
    mh->ncmds = uint32_t(commands.size());
    mh->sizeofcmds = total;
    error = Error::None;
    return true;
}

bool MachOEditor::HasDeviceSlice() const {
    for (const Slice& slice : m_slices) {
        Header header;
        if (ReadHeader(slice, header) &&
            (header.cputype == uint32_t(CPU_TYPE_ARM64) || header.cputype == uint32_t(CPU_TYPE_ARM) ||
             header.cputype == uint32_t(CPU_TYPE_ARM64_32))) {
            return true;
        }
    }
    return false;
}

uint32_t MachOEditor::FileType() const {
    Header header;
    if (m_slices.empty() || !ReadHeader(m_slices.front(), header)) {
        return 0;
    }
    return header.filetype;
}

bool MachOEditor::IsDylibCommand(uint32_t cmd) {
    return cmd == LC_LOAD_DYLIB || cmd == LC_LOAD_WEAK_DYLIB || cmd == LC_REEXPORT_DYLIB ||
           cmd == LC_LAZY_LOAD_DYLIB || cmd == LC_LOAD_UPWARD_DYLIB;
}

std::string MachOEditor::CommandString(const Command& command, uint32_t offsetField) {
    if (command.size() < offsetField + 4) {
        return std::string();
    }
    const uint32_t offset = ReadLE32(command.data() + offsetField);
    if (offset >= command.size()) {
        return std::string();
    }
    const char* start = reinterpret_cast<const char*>(command.data() + offset);
    return std::string(start, strnlen(start, command.size() - offset));
}

MachOEditor::Command MachOEditor::MakeDylibCommand(uint32_t cmd, const std::string& path, bool is64,
                                                   uint32_t timestamp, uint32_t current,
                                                   uint32_t compat) {
    const uint32_t size = Align(uint32_t(sizeof(dylib_command) + path.size() + 1), is64 ? 8 : 4);
    Command command(size, 0);
    dylib_command dc;
    dc.cmd = cmd;
    dc.cmdsize = size;
    dc.dylib.name.offset = sizeof(dylib_command);
    dc.dylib.timestamp = timestamp;
    dc.dylib.current_version = current;
    dc.dylib.compatibility_version = compat;
    memcpy(command.data(), &dc, sizeof(dc));
    memcpy(command.data() + sizeof(dylib_command), path.data(), path.size());
    return command;
}

MachOEditor::Command MachOEditor::MakeRpathCommand(const std::string& path, bool is64) {
    const uint32_t size = Align(uint32_t(sizeof(rpath_command) + path.size() + 1), is64 ? 8 : 4);
    Command command(size, 0);
    rpath_command rc;
    rc.cmd = LC_RPATH;
    rc.cmdsize = size;
    rc.path.offset = sizeof(rpath_command);
    memcpy(command.data(), &rc, sizeof(rc));
    memcpy(command.data() + sizeof(rpath_command), path.data(), path.size());
    return command;
}

std::vector<std::string> MachOEditor::DylibPaths(bool requiredOnly) const {
    std::vector<std::string> paths;
    for (const Slice& slice : m_slices) {
        Header header;
        std::vector<Command> commands;
        if (!ReadHeader(slice, header) || !ReadCommands(slice, header, commands)) continue;
        for (const Command& command : commands) {
            const uint32_t cmd = ReadLE32(command.data());
            if (requiredOnly && cmd == LC_LOAD_WEAK_DYLIB) continue;
            if (IsDylibCommand(cmd)) {
                std::string path = CommandString(command, offsetof(dylib_command, dylib.name.offset));
                if (!path.empty() && std::find(paths.begin(), paths.end(), path) == paths.end()) {
                    paths.push_back(path);
                }
            }
        }
    }
    return paths;
}

// Each edit first builds the new command list for every slice and only writes
// once all of them fit, so a failed edit never leaves a half-patched file.
bool MachOEditor::Commit(const std::vector<PendingSlice>& pending, Error& error) {
    for (const PendingSlice& p : pending) {
        Header header;
        ReadHeader(m_slices[p.index], header);
        uint32_t total = 0;
        for (const Command& c : p.commands) total += uint32_t(c.size());
        if (header.headerSize + total > CommandAreaLimit(m_slices[p.index], p.commands)) {
            error = Error::NoSpace;
            return false;
        }
    }
    for (const PendingSlice& p : pending) {
        Header header;
        ReadHeader(m_slices[p.index], header);
        if (!WriteCommands(m_slices[p.index], header, p.commands, error)) return false;
    }
    return true;
}

bool MachOEditor::AddDylib(const std::string& path, bool weak, Error& error) {
    const uint32_t wanted = weak ? uint32_t(LC_LOAD_WEAK_DYLIB) : uint32_t(LC_LOAD_DYLIB);
    std::vector<PendingSlice> pending;
    for (size_t i = 0; i < m_slices.size(); i++) {
        Header header;
        std::vector<Command> commands;
        if (!ReadHeader(m_slices[i], header) || !ReadCommands(m_slices[i], header, commands)) {
            error = Error::Malformed;
            return false;
        }
        bool found = false;
        for (Command& command : commands) {
            const uint32_t cmd = ReadLE32(command.data());
            if ((cmd == LC_LOAD_DYLIB || cmd == LC_LOAD_WEAK_DYLIB) &&
                CommandString(command, offsetof(dylib_command, dylib.name.offset)) == path) {
                WriteLE32(command.data(), wanted);
                found = true;
            }
        }
        if (!found) {
            commands.push_back(MakeDylibCommand(wanted, path, header.is64, 2, 0, 0));
        }
        pending.push_back(PendingSlice{i, std::move(commands)});
    }
    if (!Commit(pending, error)) return false;
    error = Error::None;
    return true;
}

bool MachOEditor::AddRpath(const std::string& path, Error& error) {
    std::vector<PendingSlice> pending;
    for (size_t i = 0; i < m_slices.size(); i++) {
        Header header;
        std::vector<Command> commands;
        if (!ReadHeader(m_slices[i], header) || !ReadCommands(m_slices[i], header, commands)) {
            error = Error::Malformed;
            return false;
        }
        bool found = false;
        for (const Command& command : commands) {
            if (ReadLE32(command.data()) == LC_RPATH &&
                CommandString(command, offsetof(rpath_command, path.offset)) == path) {
                found = true;
                break;
            }
        }
        if (found) continue;
        commands.push_back(MakeRpathCommand(path, header.is64));
        pending.push_back(PendingSlice{i, std::move(commands)});
    }
    if (!Commit(pending, error)) return false;
    error = Error::None;
    return true;
}

bool MachOEditor::ChangeDylib(const std::string& oldPath, const std::string& newPath,
                              bool& changed, Error& error) {
    changed = false;
    std::vector<PendingSlice> pending;
    for (size_t i = 0; i < m_slices.size(); i++) {
        Header header;
        std::vector<Command> commands;
        if (!ReadHeader(m_slices[i], header) || !ReadCommands(m_slices[i], header, commands)) {
            error = Error::Malformed;
            return false;
        }
        bool sliceChanged = false;
        for (Command& command : commands) {
            const uint32_t cmd = ReadLE32(command.data());
            if (!IsDylibCommand(cmd) ||
                CommandString(command, offsetof(dylib_command, dylib.name.offset)) != oldPath) {
                continue;
            }
            dylib_command dc;
            memcpy(&dc, command.data(), sizeof(dc));
            command = MakeDylibCommand(cmd, newPath, header.is64, dc.dylib.timestamp,
                                       dc.dylib.current_version, dc.dylib.compatibility_version);
            sliceChanged = true;
        }
        if (sliceChanged) {
            pending.push_back(PendingSlice{i, std::move(commands)});
        }
    }
    if (!Commit(pending, error)) return false;
    changed = !pending.empty();
    error = Error::None;
    return true;
}

} // namespace preen
