with Guikit.Error_Log;
with Hostkit.Console;
with Hostkit.Fs;

with Archive.Application;
with Archive.Application.Windows;
with Archive.Localization;

procedure Archive.Main is
begin
   --  A windowed program on Windows (linked for the GUI subsystem, so no
   --  console window opens beside its own): its standard streams go to the
   --  console of the shell that started it, if one did.
   Hostkit.Console.Attach_To_Parent_Console;
   --  What goes wrong is also written to archive's log file: started from a
   --  menu, the window has no visible standard error on Windows or macOS.
   Guikit.Error_Log.Open (Hostkit.Fs.Log_Directory, "archive");
   --  Numbers, sizes, dates and the folding of names come from i18n's data
   --  in archive's own share/i18n, found from the executable.
   Archive.Localization.Locate_Locale_Data;

   Archive.Application.Run;
exception
   --  The window's own failure, already logged with its cause where it
   --  happened (Archive.Application.Windows.Run).
   when Archive.Application.Windows.Desktop_Error =>
      raise;
   --  A crash: written to the log, where a window started from a menu can
   --  still be asked what happened, then raised on to end the program.
   when Error : others =>
      Guikit.Error_Log.Write_Exception (Error, Archive.Localization.Text ("log.stopped"));
      raise;
end Archive.Main;
