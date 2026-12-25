import AppKit

// Wait for the old event tap and menu item to be released before starting AppKit.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--relaunch-after",
   let parent = Int32(CommandLine.arguments[2]), parent > 1 {
    for _ in 0..<300 {
        if getppid() != parent { break }
        usleep(50_000)
    }
    if getppid() == parent { exit(1) }
}

// This project intentionally has no Storyboard or Nib. NSApplicationMain alone
// therefore cannot instantiate an application delegate; retain it explicitly
// for the full lifetime of the application run loop.
let application = NSApplication.shared
let applicationDelegate = AppDelegate()
application.delegate = applicationDelegate
application.run()
