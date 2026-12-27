-- Configure only the private, mounted release image.
on run argv
    set mountPath to item 1 of argv
    set imageFolder to (POSIX file mountPath) as alias
    tell application "Finder"
        set imageWindow to make new Finder window to imageFolder
        try
            set toolbar visible of imageWindow to false
            set statusbar visible of imageWindow to false
            set current view of imageWindow to icon view
            set options to icon view options of imageWindow
            set arrangement of options to not arranged
            set icon size of options to 96
            set text size of options to 13
            set background picture of options to (POSIX file (mountPath & "/.background/install.png")) as alias
            set position of item "Whole.app" of imageFolder to {120, 92}
            set position of item "Applications" of imageFolder to {380, 92}
            update imageFolder without registering applications
            delay 1
            -- Keep desktop tiling from overriding the saved bounds while Finder writes them.
            set collapsed of imageWindow to true
            delay 0.6
            set bounds of imageWindow to {150, 150, 650, 420}
            delay 0.6
            close imageWindow
            -- Finder flushes .DS_Store asynchronously after closing the window.
            delay 2
        on error reason number code
            try
                close imageWindow
            end try
            error reason number code
        end try
    end tell
end run
