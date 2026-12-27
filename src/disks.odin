#+build linux
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import linux "core:sys/linux"
import "core:sys/posix"

Mount :: struct {
	device:             linux.Dev,
	root, path, source: string,
}

// Mount tables use octal escapes; udev labels use hexadecimal escapes.
escaped_decode :: proc(value: string, hexadecimal := false) -> string {
	out := make([dynamic]u8, 0, len(value))
	for i := 0; i < len(value); i += 1 {
		if value[i] == '\\' && i + 3 < len(value) {
			digits, base := value[i + 1:i + 4], 8
			if hexadecimal {
				if value[i + 1] != 'x' {append(&out, value[i]); continue}
				digits, base = value[i + 2:i + 4], 16
			}
			if byte, ok := strconv.parse_u64(digits, base); ok && byte > 0 && byte <= 255 {
				append(&out, u8(byte))
				i += 3
				continue
			}
		}
		append(&out, value[i])
	}
	return string(out[:])
}

mounts_parse :: proc(data: string) -> [dynamic]Mount {
	mounts: [dynamic]Mount
	for line in strings.split(data, "\n", context.temp_allocator) {
		separator := strings.index(line, " - ")
		if separator < 0 {continue}
		head := strings.fields(line[:separator], context.temp_allocator)
		tail := strings.fields(line[separator + 3:], context.temp_allocator)
		if len(head) < 6 || len(tail) < 3 {continue}
		colon := strings.index(head[2], ":")
		if colon < 0 {continue}
		ma, ma_ok := strconv.parse_u64(head[2][:colon], 10)
		mi, mi_ok := strconv.parse_u64(head[2][colon + 1:], 10)
		if !ma_ok || !mi_ok || ma > u64(max(u32)) || mi > u64(max(u32)) {continue}
		append(
			&mounts,
			Mount {
				device = linux.makedev(u32(ma), u32(mi)),
				root = escaped_decode(head[3]),
				path = escaped_decode(head[4]),
				source = escaped_decode(tail[1]),
			},
		)
	}
	return mounts
}

mounts_destroy :: proc(mounts: [dynamic]Mount) {
	for mount in mounts {delete(mount.root); delete(mount.path); delete(mount.source)}
	delete(mounts)
}

mounts_read :: proc() -> ([dynamic]Mount, os.Error) {
	data, err := os.read_entire_file("/proc/self/mountinfo", context.temp_allocator)
	if err != nil {return nil, err}
	mounts := mounts_parse(string(data))
	for &mount in mounts {
		// Btrfs st_dev is not the block device number. Device aliases also occur.
		if strings.has_prefix(mount.source, "/dev/") {
			name := strings.clone_to_cstring(mount.source, context.temp_allocator)
			stat: linux.Stat
			if linux.stat(name, &stat) == .NONE {mount.device = stat.rdev}
		}
	}
	return mounts, nil
}

mount_path :: proc(mounts: []Mount, device: linux.Dev) -> string {
	chosen := -1
	for mount, i in mounts {
		if mount.device != device {continue}
		if chosen < 0 ||
		   mount.path == "/" ||
		   (mounts[chosen].path != "/" &&
				   ((mount.root == "/" && mounts[chosen].root != "/") ||
						   (mount.root == mounts[chosen].root &&
								   len(mount.path) < len(mounts[chosen].path)))) {
			chosen = i
		}
	}
	return chosen < 0 ? "" : mounts[chosen].path
}

space_query :: proc(path: string) -> Space_Info {
	name := strings.clone_to_cstring(path, context.temp_allocator)
	info: posix.statvfs_t
	if posix.statvfs(name, &info) != .OK {return {}}
	blocks, size := u64(info.f_bavail), u64(info.f_frsize)
	if size == 0 || blocks > u64(max(i64)) / size {return {}}
	total := u64(info.f_blocks)
	if total > u64(max(i64)) / size {return {}}
	return {available = i64(blocks * size), total = i64(total * size), valid = true}
}

disks_destroy :: proc(disks: [dynamic]Disk) {
	for disk in disks {delete(disk.device); delete(disk.label); delete(disk.path)}
	delete(disks)
}

disks_read :: proc() -> (disks: [dynamic]Disk, err: string) {
	mounts, mount_err := mounts_read()
	if mount_err != nil {return nil, "cannot read mounted filesystems"}
	defer mounts_destroy(mounts)
	entries, dir_err := os.read_all_directory_by_path("/sys/class/block", context.temp_allocator)
	if dir_err != nil {return nil, "cannot list disks"}
	append(&disks, Disk{label = strings.clone("filesystem"), path = strings.clone("/")})
	for entry in entries {
		dev_bytes, dev_err := os.read_entire_file(
			fmt.tprintf("/sys/class/block/%s/dev", entry.name),
			context.temp_allocator,
		)
		if dev_err != nil {continue}
		dev_str := strings.trim_space(string(dev_bytes))
		colon := strings.index_byte(dev_str, ':')
		if colon < 0 {continue}
		ma, ma_ok := strconv.parse_u64(dev_str[:colon], 10)
		mi, mi_ok := strconv.parse_u64(dev_str[colon + 1:], 10)
		if !ma_ok || !mi_ok || ma > u64(max(u32)) || mi > u64(max(u32)) {continue}
		udev_bytes, udev_err := os.read_entire_file(
			fmt.tprintf("/run/udev/data/b%s", dev_str),
			context.temp_allocator,
		)
		if udev_err != nil {continue}
		usage, label, ignore := "", "", ""
		udev_str := string(udev_bytes)
		for line in strings.split_lines_iterator(&udev_str) {
			if !strings.has_prefix(line, "E:") {continue}
			key, sep, val := strings.partition(line[2:], "=")
			if sep == "" {continue}
			switch key {
			case "ID_FS_USAGE":
				usage = val
			case "ID_FS_LABEL_ENC":
				label = val
			case "UDISKS_IGNORE":
				ignore = val
			}
		}
		if usage != "filesystem" || ignore == "1" {continue}
		devname := entry.name
		if uev_bytes, uev_err := os.read_entire_file(
			fmt.tprintf("/sys/class/block/%s/uevent", entry.name),
			context.temp_allocator,
		); uev_err == nil {
			uev_str := string(uev_bytes)
			for line in strings.split_lines_iterator(&uev_str) {
				if key, sep, val := strings.partition(line, "="); sep != "" && key == "DEVNAME" {
					devname = val
					break
				}
			}
		}
		name := fmt.tprintf("/dev/%s", devname)
		path := mount_path(mounts[:], linux.makedev(u32(ma), u32(mi)))
		if path == "/" {continue} 	// The existing filesystem place covers this volume.
		owned_label := escaped_decode(label, true)
		if owned_label == "" {replace_owned(&owned_label, entry.name)}
		append(
			&disks,
			Disk{device = strings.clone(name), label = owned_label, path = strings.clone(path)},
		)
	}
	slice.sort_by(disks[1:], proc(a, b: Disk) -> bool {
		if a.label != b.label {return a.label < b.label}
		return a.device < b.device
	})
	return
}
