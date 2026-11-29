-- Unquarantine: drop apps/files onto this app (or its Dock icon) to remove
-- the com.apple.quarantine flag. Double-click it to pick items instead.

on run
	set theItems to choose file with prompt "Choose apps or files to remove from quarantine:" with multiple selections allowed
	processItems(theItems)
end run

on open theItems
	processItems(theItems)
end open

on processItems(theItems)
	set okNames to {}
	set failNames to {}
	repeat with f in theItems
		set p to POSIX path of f
		set n to do shell script "basename " & quoted form of p
		try
			do shell script "/usr/bin/xattr -dr com.apple.quarantine " & quoted form of p
			set end of okNames to n
		on error
			-- Item not owned by this user (e.g. installed by root): ask for admin rights.
			try
				do shell script "/usr/bin/xattr -dr com.apple.quarantine " & quoted form of p with administrator privileges
				set end of okNames to n
			on error
				set end of failNames to n
			end try
		end try
	end repeat

	set AppleScript's text item delimiters to ", "
	if (count of failNames) is 0 then
		display notification (okNames as text) with title "Unquarantine" subtitle "Removed from quarantine"
	else
		display dialog "Removed: " & (okNames as text) & return & "Failed: " & (failNames as text) with title "Unquarantine" buttons {"OK"} default button 1 with icon caution
	end if
	set AppleScript's text item delimiters to ""
end processItems
