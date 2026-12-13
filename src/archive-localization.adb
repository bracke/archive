with Ada.Directories;

with Hostkit.Fs;
with Hostkit.Resources;

package body Archive.Localization is

   --  The share/ directory found from the program's own executable (beside it,
   --  or above an installed bin/ or a tests/bin/), never from the directory it
   --  was started in.
   function Share_Root return String is
      Catalog : constant String := Hostkit.Resources.Beside_Executable ("share/archive.catalog");
   begin
      return
        (if Catalog /= "" then Ada.Directories.Containing_Directory (Catalog)
         else Hostkit.Fs.Join (Hostkit.Fs.Own_Executable_Directory, "share"));
   end Share_Root;

   procedure Locate_Locale_Data is
   begin
      Guikit.Locales.Locate_Locale_Data (Share_Root & "/i18n");
   end Locate_Locale_Data;

begin
   Guikit.Localization.Configure
     (Catalogue        => Share_Root & "/archive.catalog",
      Locale_Directory => Share_Root & "/locales",
      Prefix           => "archive");
end Archive.Localization;
