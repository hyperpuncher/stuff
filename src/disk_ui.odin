package main

import clay "../vendor/clay"
import "core:os"
import "core:strings"

place_destroy :: proc(place: Place) {
	delete(place.path)
	delete(place.label)
	delete(place.device)
}

places_disks :: proc(p: ^Places, disks: []Disk) -> bool {
	// Space-only updates keep owned labels, selection, and scroll unchanged.
	start := len(p.entries) - len(disks)
	same := start > 0 && p.entries[start - 1].section
	if same {
		for disk, i in disks {
			place := p.entries[start + i]
			if !place.disk ||
			   place.device != disk.device ||
			   place.path != disk.path ||
			   place.label != disk.label {same = false; break}
		}
	}
	if same {
		changed := false
		for disk, i in disks {
			if p.entries[start + i].space != disk.space {
				p.entries[start + i].space = disk.space
				changed = true
			}
		}
		return changed
	}
	selected := ""
	if p.selected >= 0 && p.selected < len(p.entries) {
		place := p.entries[p.selected]
		selected = strings.clone(
			place.device != "" ? place.device : place.path,
			context.temp_allocator,
		)
	}
	#reverse for place, i in p.entries {
		if place.disk || place.section {place_destroy(place); ordered_remove(&p.entries, i)}
	}
	if len(disks) > 0 {append(&p.entries, Place{section = true})}
	for disk in disks {
		append(
			&p.entries,
			Place {
				label = strings.clone(disk.label),
				path = strings.clone(disk.path),
				device = strings.clone(disk.device),
				icon = .PlaceFilesystem,
				disk = true,
				space = disk.space,
			},
		)
	}
	p.selected = clamp(p.selected, 0, max(0, len(p.entries) - 1))
	for place, i in p.entries {
		if (place.device != "" ? place.device : place.path) == selected {p.selected = i; break}
	}
	return true
}

place_can_unmount :: proc(place: Place) -> bool {
	return place.device != "" && place.path != "" && place.path != "/"
}

place_unmount_at :: proc(place: Place, g: Geometry, x: f32) -> bool {
	return place_can_unmount(place) && x >= g.sidebar - 32 * g.scale
}

place_open :: proc(b: ^Browser, index: int, unmount := false, new_tab := false) -> os.Error {
	if index < 0 || index >= len(b.places.entries) {return nil}
	place := b.places.entries[index]
	if place.section {return nil}
	if !unmount && place.path != "" {
		if new_tab {return tab_open(b, place.path, activate = false)}
		return browser_navigate(b, place.path)
	}
	if unmount && !place_can_unmount(place) {return nil}
	if b.pending_disk != nil {return nil}
	if b.storage == nil {browser_message(b, "disk mounting is unavailable"); return nil}
	browser_message(b, "")
	op := new(Disk_Operation)
	op.device, op.origin, op.mountpoint =
		strings.clone(place.device), strings.clone(b.path), strings.clone(place.path)
	op.unmount, op.new_tab = unmount, new_tab
	b.pending_disk = op
	storage_submit(b.storage, op)
	return nil
}

place_unmount_id :: proc(index: int) -> clay.ElementId {return clay.ID("unmount", u32(index))}

Disk :: struct {
	device, label, path: string, // Owned; an empty path means unmounted.
	space:               Space_Info,
}

Space_Info :: struct {
	available, total: i64,
	valid:            bool,
}

disk_used_fraction :: proc(space: Space_Info) -> f32 {
	if !space.valid || space.total <= 0 {return 0}
	return f32(clamp(1 - f64(space.available) / f64(space.total), 0, 1))
}

// The worker owns this request until it transfers it back in a result.
// The UI borrows device/origin/unmount for pending feedback; these never change.
Disk_Operation :: struct {
	device, origin, mountpoint: string,
	unmount, new_tab:           bool,
	error:                      string,
}

disk_operation_destroy :: proc(op: ^Disk_Operation) {
	if op == nil {return}
	delete(op.device)
	delete(op.origin)
	delete(op.mountpoint)
	delete(op.error)
	free(op)
}
