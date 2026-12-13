with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with Project_Tools.Files;
with Project_Tools.Packaging;

--  archive's installers, built from the staged tree its download package is
--  made from (bin/archive, share/, README.md, INSTALL.md):
--
--    package_installers linux   STAGED VERSION OUT
--    package_installers macos   STAGED VERSION OUT PLATFORM
--    package_installers windows STAGED VERSION OUT PLATFORM
--
--  writing archive-VERSION-linux-x86_64.deb and .rpm, the .dmg, or
--  archive-VERSION-PLATFORM-setup.exe to OUT. Run it from the repository
--  root: it reads alire.toml and packaging/. The mechanics are
--  Project_Tools.Packaging's; what is here is what archive's packages say
--  about it.
procedure Package_Installers is

   use Ada.Strings.Unbounded;

   package Packaging renames Project_Tools.Packaging;

   function "+" (Item : String) return Unbounded_String renames To_Unbounded_String;

   procedure Usage is
   begin
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error,
         "usage: package_installers linux STAGED VERSION OUT" & ASCII.LF
         & "       package_installers macos|windows STAGED VERSION OUT PLATFORM");
      Ada.Command_Line.Set_Exit_Status (2);
   end Usage;

   function Argument (Number : Positive) return String is (Ada.Command_Line.Argument (Number));

begin
   if Ada.Command_Line.Argument_Count < 4 then
      Usage;
      return;
   end if;

   declare
      Manifest : constant String := Project_Tools.Files.Read_Raw_File ("alire.toml");
      App      : constant Packaging.Application :=
        (Program      => +"archive",
         Display_Name => +"Archive",
         Identifier   => +"dk.bracke.archive",
         Summary      => +"Graphical archive manager",
         Description  =>
           +("archive browses, verifies, extracts and updates archives -- ZIP, TAR," & ASCII.LF
             & "gzip, 7z, bzip2, XZ, Zstandard, CAB, CPIO, ISO 9660, AR and stored RAR --" & ASCII.LF
             & "in a window drawn with Vulkan. It is written in Ada."),
         Maintainer   => +Packaging.Manifest_Value (Manifest, "maintainers"),
         Homepage     => +Packaging.Manifest_Value (Manifest, "website"),
         License      => +Packaging.Manifest_Value (Manifest, "licenses"),
         Deb_Section  => +"utils",
         Mac_Category => +"public.app-category.utilities",
         Mac_Icon     => +"packaging/macos/archive.icns");
      Format  : constant String := Argument (1);
      Staged  : constant String := Argument (2);
      Version : constant String := Argument (3);
      Output  : constant String := Argument (4);
   begin
      if Format = "linux" and then Ada.Command_Line.Argument_Count = 4 then
         --  Besides /opt/archive, where the desktop looks for them: the menu
         --  entry, which offers archive for the archive types it opens, and
         --  the icon.
         Packaging.Build_Linux_Packages
           (App, Staged, Version, Output,
            Extras         =>
              [(Source      => +"packaging/linux/archive.desktop",
                Destination => +"/usr/share/applications/archive.desktop"),
               (Source      => +"share/icons/hicolor/scalable/apps/archive.svg",
                Destination => +"/usr/share/icons/hicolor/scalable/apps/archive.svg")],
            --  A font to draw with, which archive looks for but does not need.
            Deb_Recommends => [1 => +"fonts-dejavu-core | fonts-noto-core"]);
      elsif Format = "macos" and then Ada.Command_Line.Argument_Count = 5 then
         Packaging.Build_Mac_Disk_Image (App, Staged, Version, Output, Platform => Argument (5));
      elsif Format = "windows" and then Ada.Command_Line.Argument_Count = 5 then
         Packaging.Build_Windows_Installer
           (Script      => "packaging/windows/archive.iss",
            Staged      => Staged,
            Version     => Version,
            Output_Dir  => Output,
            Output_Name => "archive-" & Version & "-" & Argument (5) & "-setup");
      else
         Usage;
      end if;
   end;
exception
   when Error : Packaging.Packaging_Error =>
      Ada.Text_IO.Put_Line
        (Ada.Text_IO.Standard_Error, "package_installers: " & Ada.Exceptions.Exception_Message (Error));
      Ada.Command_Line.Set_Exit_Status (1);
end Package_Installers;
