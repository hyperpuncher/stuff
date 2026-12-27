package main

import clay "../vendor/clay"
import sdl "vendor:sdl3"

Theme :: struct {
	background, panel, border, text, muted:                       clay.Color,
	selected, inactive_selection, hover, hover_selected, pressed: clay.Color,
	primary, primary_hover, primary_pressed, primary_text:        clay.Color,
	destructive, destructive_hover, destructive_pressed:          clay.Color,
	destructive_text:                                             clay.Color,
}

DARK_THEME :: Theme {
	background          = {20, 20, 20, 255},
	panel               = {28, 28, 28, 255},
	border              = {48, 48, 48, 255},
	text                = {224, 224, 224, 255},
	muted               = {150, 150, 150, 255},
	selected            = {52, 52, 52, 255},
	inactive_selection  = {36, 36, 36, 255},
	hover               = {42, 42, 42, 255},
	hover_selected      = {62, 62, 62, 255},
	pressed             = {68, 68, 68, 255},
	primary             = {224, 224, 224, 255},
	primary_hover       = {240, 240, 240, 255},
	primary_pressed     = {196, 196, 196, 255},
	primary_text        = {20, 20, 20, 255},
	destructive         = {185, 48, 48, 255},
	destructive_hover   = {205, 58, 58, 255},
	destructive_pressed = {155, 38, 38, 255},
	destructive_text    = {255, 255, 255, 255},
}

LIGHT_THEME :: Theme {
	background          = {248, 248, 248, 255},
	panel               = {240, 240, 240, 255},
	border              = {218, 218, 218, 255},
	text                = {32, 32, 32, 255},
	muted               = {88, 88, 88, 255},
	selected            = {220, 220, 220, 255},
	inactive_selection  = {232, 232, 232, 255},
	hover               = {228, 228, 228, 255},
	hover_selected      = {208, 208, 208, 255},
	pressed             = {196, 196, 196, 255},
	primary             = {32, 32, 32, 255},
	primary_hover       = {52, 52, 52, 255},
	primary_pressed     = {16, 16, 16, 255},
	primary_text        = {248, 248, 248, 255},
	destructive         = {204, 42, 42, 255},
	destructive_hover   = {184, 34, 34, 255},
	destructive_pressed = {160, 28, 28, 255},
	destructive_text    = {255, 255, 255, 255},
}

// Preserve the dark default when the desktop reports no preference.
theme := DARK_THEME

theme_apply :: proc(p: ^Painter, system: sdl.SystemTheme) -> bool {
	next := DARK_THEME
	if system == .LIGHT {next = LIGHT_THEME}
	if theme == next {return false}
	theme = next
	for _, kind in p.icons {
		color := icon_color(kind)
		for icon in ([2]^sdl.Texture{p.icons[kind], p.large_icons[kind]}) {
			if icon !=
			   nil {sdl_check(sdl.SetTextureColorMod(icon, u8(color[0]), u8(color[1]), u8(color[2])))}
		}
	}
	return true
}
