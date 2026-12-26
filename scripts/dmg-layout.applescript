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
            set bounds of imageWindow to {150, 150, 710, 456}
            set options to icon view options of imageWindow
            set arrangement of options to not arranged
            set icon size of options to 96
            set text size of options to 13
            set background picture of options to (POSIX file (mountPath & "/.background/install.png")) as alias
            set position of item "Whole.app" of imageFolder to {142, 135}
            set position of item "Applications" of imageFolder to {418, 135}
            update imageFolder without registering applications
            delay 1
            close imageWindow
        on error reason number code
            try
                close imageWindow
            end try
            error reason number code
        end try
    end tell
end run
