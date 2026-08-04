// Package ui は AppKit（DarwinKit）の UI を担う。1つの NSStatusItem に合成
// ウィジェット画像を載せ、左クリックで NSPopover（詳細ダッシュボード）、右クリックで
// NSMenu（設定/終了）を出す。更新は dispatch.MainQueue 経由でメインスレッドに限定。
package ui
