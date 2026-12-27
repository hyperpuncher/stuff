#+build linux
package main

import "core:os"
import "core:strings"
import linux "core:sys/linux"
import "core:time"

stat_file_type :: proc(mode: linux.Mode) -> os.File_Type {
	switch mode & linux.S_IFMT {
	case linux.S_IFBLK:
		return .Block_Device
	case linux.S_IFCHR:
		return .Character_Device
	case linux.S_IFDIR:
		return .Directory
	case linux.S_IFIFO:
		return .Named_Pipe
	case linux.S_IFLNK:
		return .Symlink
	case linux.S_IFREG:
		return .Regular
	case linux.S_IFSOCK:
		return .Socket
	}
	return .Undetermined
}

// One getdents pass and one fstatat per entry. core:os's directory iterator
// pays an O_PATH open, a statx, and a /proc readlink per entry, which measured
// six times slower on a 100k folder.
list_entries :: proc(dir: ^os.File, folder: string) -> (entries: []os.File_Info, err: os.Error) {
	fd := linux.Fd(os.fd(dir))
	buffer := make([]u8, 64 * 1024)
	defer delete(buffer)
	prefix := strings.concatenate({folder == "/" ? "" : folder, "/"})
	defer delete(prefix)
	out := make([dynamic]os.File_Info, 0, 256)
	for {
		n, read_err := linux.getdents(fd, buffer)
		if read_err == linux.Errno.EINTR {continue}
		if read_err != .NONE {
			for &info in out {os.file_info_delete(info, context.allocator)}
			delete(out)
			return nil, read_err
		}
		if n == 0 {break}
		offset := 0
		for d in linux.dirent_iterate_buf(buffer[:n], &offset) {
			name := linux.dirent_name(d)
			if name == "." || name == ".." {continue}
			st: linux.Stat
			// Entries that vanish mid-scan are skipped, not failures.
			if linux.fstatat(fd, cstring(raw_data(name)), &st, {.SYMLINK_NOFOLLOW}) !=
			   .NONE {continue}
			fullpath := strings.concatenate({prefix, name})
			append(
				&out,
				os.File_Info {
					fullpath          = fullpath,
					// core:os owns only fullpath; name aliases it (file_info_delete).
					name              = fullpath[len(prefix):],
					inode             = u128(u64(st.ino)),
					device            = u64(st.dev),
					size              = i64(st.size),
					mode              = transmute(os.Permissions)(0o7777 & transmute(u32)st.mode),
					type              = stat_file_type(st.mode),
					modification_time = time.Time {
						i64(st.mtime.time_sec) * i64(time.Second) + i64(st.mtime.time_nsec),
					},
				},
			)
		}
	}
	entries = out[:]
	return
}

entry_is_directory :: proc(entry: os.File_Info) -> bool {
	is_directory := entry.type == .Directory
	if entry.type == .Symlink {
		path := strings.clone_to_cstring(entry.fullpath, context.temp_allocator)
		info: linux.Stat
		is_directory =
			linux.stat(path, &info) == .NONE && info.mode & linux.S_IFMT == linux.S_IFDIR
	}
	return is_directory
}

// Returns an owned canonical path, owned entries, and the folder's device.
folder_read :: proc(
	path: string,
) -> (
	absolute: string,
	entries: []os.File_Info,
	device: u64,
	err: os.Error,
) {
	dir := directory_open(path) or_return
	defer os.close(dir)
	absolute = strings.clone(os.name(dir))
	entries, err = list_entries(dir, absolute)
	if err != nil {delete(absolute); return "", nil, 0, err}
	info: linux.Stat
	if linux.fstat(linux.Fd(os.fd(dir)), &info) == .NONE {device = u64(info.dev)}
	return
}

// An owned canonical path for an existing folder.
folder_canonical :: proc(path: string) -> (canonical: string, err: os.Error) {
	dir := directory_open(path) or_return
	defer os.close(dir)
	return strings.clone(os.name(dir)), nil
}
