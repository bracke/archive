with Ada.Command_Line;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces;

with GNAT.OS_Lib;

with Imagelib;

with Archive.Commands;
with Archive.Archives.Entries;
with Archive.Archives.Errors;
with Archive.Archives.Index;
with Archive.Archives.Readers.Dispatch;
with Archive.Types;
with Archive.Archives.Formats;
with Archive.Extraction.Paths;
with Archive.Verification.CRC32;
with Archive_Icons;

with Project_Tools.Files;
with Project_Tools.Processes;
with Project_Tools.Text;
with Tarlib;
with Tarlib.Errors;
with Tarlib.Outputs;
with Tarlib.Writers;
with Zlib;

procedure Check_All is
   use Ada.Strings.Unbounded;
   use Ada.Text_IO;
   use Project_Tools.Text;
   use type Archive.Archives.Entries.Entry_Kind;
   use type Archive.Archives.Entries.Path_Safety;
   use type Archive.Archives.Errors.Error_Code;
   use type Archive.Archives.Formats.Detection_Status;
   use type Archive.Archives.Formats.Format_Id;
   use type Tarlib.Errors.Status_Code;
   use type Zlib.Status_Code;
   use type Archive.Extraction.Paths.Path_Decision;
   use type Archive.Types.CRC32_Value;
   use type Ada.Directories.File_Kind;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   function Tests_Root return String is
      Here : constant String := Ada.Directories.Current_Directory;
   begin
      if Ada.Directories.Exists (Here & "/archive_tests.gpr") then
         return Here;
      elsif Ada.Directories.Exists (Here & "/../archive_tests.gpr") then
         return Ada.Directories.Full_Name (Here & "/..");
      elsif Ada.Directories.Exists (Here & "/tests/archive_tests.gpr") then
         return Ada.Directories.Full_Name (Here & "/tests");
      else
         return Here;
      end if;
   end Tests_Root;

   Tests : constant String := Tests_Root;
   Root  : constant String := Ada.Directories.Full_Name (Tests & "/..");
   Alr   : constant String := Project_Tools.Processes.Locate_Command ("alr");
   Gnatprove : constant String := Project_Tools.Processes.Locate_Command ("gnatprove");

   procedure Run
     (Label   : String;
      Dir     : String;
      Program : String;
      Args    : GNAT.OS_Lib.Argument_List;
      Quiet   : Boolean := False) renames Project_Tools.Processes.Run;

   function Is_Generated_Directory_Name (Name : String) return Boolean is
   begin
      return Name = "bin"
        or else Name = "obj"
        or else Name = "proof"
        or else Name = "alire"
        or else Name = ".git";
   end Is_Generated_Directory_Name;

   function Is_Release_Temporary_Artifact_Name (Name : String) return Boolean is
   begin
      return Ends_With (Name, ".archive-tmp")
        or else Ends_With (Name, ".archive-old")
        or else Ends_With (Name, ".tmp")
        or else Name = "release-staging"
        or else Name = "package-staging";
   end Is_Release_Temporary_Artifact_Name;

   function Is_Ada_File (Name : String) return Boolean is
   begin
      return Ends_With (Name, ".adb") or else Ends_With (Name, ".ads");
   end Is_Ada_File;

   function Is_Script_Name (Name : String) return Boolean is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Name);
   begin
      return Ends_With (Lower, ".sh")
        or else Ends_With (Lower, ".bash")
        or else Ends_With (Lower, ".py")
        or else Ends_With (Lower, ".ps1")
        or else Ends_With (Lower, ".rb")
        or else Ends_With (Lower, ".pl");
   end Is_Script_Name;

   procedure Fail (Message : String) is
   begin
      Put_Line (Standard_Error, Message);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      raise Program_Error;
   end Fail;

   function Has_Shebang (Path : String) return Boolean is
      File   : Ada.Text_IO.File_Type;
      Buffer : String (1 .. 2);
      Last   : Natural := 0;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      if not Ada.Text_IO.End_Of_File (File) then
         Ada.Text_IO.Get_Line (File, Buffer, Last);
      end if;
      Ada.Text_IO.Close (File);
      return Last = 2 and then Buffer = "#!";
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         return False;
   end Has_Shebang;

   procedure Check_Ada_Source_File (Path : String) is
      Content : constant String := To_String (Read_Text_File (Path));
      BZip2_Child_Encoder : constant String := "BZip2" & "_Encoder";
      Zstd_Child_Encoder  : constant String := "Zstd" & "_Encoder";
      XZ_Array_Encoder    : constant String := "Zlib." & "XZ_LZMA2 (";
   begin
      if Ends_With (Path, "/tests/src/check_all.adb") then
         if Contains (Content, BZip2_Child_Encoder)
           or else Contains (Content, Zstd_Child_Encoder)
           or else Contains (Content, XZ_Array_Encoder)
         then
            Fail (Path & ": release tooling must use root zlib file encoders for standalone fixtures");
         end if;
         return;
      end if;

      if Ends_With (Path, "/tests/src/archive_suite-core.adb")
        and then
          (Contains (Content, BZip2_Child_Encoder)
           or else Contains (Content, Zstd_Child_Encoder)
           or else Contains (Content, XZ_Array_Encoder))
      then
         Fail (Path & ": AUnit fixtures must use root zlib file encoders for standalone fixtures");
      end if;

      if Contains (Path, "/archive/src/") then
         if Contains (Content, "GNAT.OS_Lib.Spawn")
           or else Contains (Content, "Run_Shell")
         then
            Fail (Path & ": external archive/tool process use is not allowed");
         end if;
      end if;

      if Contains (Content, "with Zlib.Raw_Inflate")
        or else Contains (Content, "with Zlib.Stream_Inflate")
        or else Contains (Content, "with Zlib.Wrapper")
      then
         Fail (Path & ": direct internal zlib package import is not allowed");
      end if;

      if Contains (Path, "/archive/src/")
        and then not Ends_With (Path, "/archive-compression-zlib.adb")
        and then
          (Contains (Content, " Zlib.Inflate")
           or else Contains (Content, "Inflate_With_Header")
           or else Contains (Content, "Inflate_Raw"))
      then
         Fail (Path & ": inflate operations must go through Archive.Compression.Zlib");
      end if;

      --  Deflate/gzip *output* must go through Archive.Compression.Zlib, so
      --  the zlib compressor entry points are forbidden in app sources. The
      --  gzip *reader* legitimately consults zlib to parse a header
      --  (Zlib.Read_GZip_Header / Zlib.GZip_Metadata), which is not output --
      --  hence the entry points are named explicitly rather than matching a
      --  bare " Zlib.GZip".
      if Contains (Path, "/archive/src/")
        and then not Ends_With (Path, "/archive-compression-zlib.adb")
        and then
          (Contains (Content, " Zlib.GZip (")
           or else Contains (Content, " Zlib.GZip_File")
           or else Contains (Content, " Zlib.GZip_Members")
           or else Contains (Content, " Zlib.GZip_Bound")
           or else Contains (Content, " Zlib.Deflate")
           or else Contains (Content, "Deflate_Raw"))
      then
         Fail (Path & ": deflate/gzip output must go through Archive.Compression.Zlib");
      end if;

      if Contains (Content, "with Tarlib.Internal") then
         Fail (Path & ": archive must use only public tarlib packages");
      end if;

      if Contains (Path, "/archive/src/archive-writes-")
        and then Contains (Content, "pragma Elaborate_Body")
        and then not Contains (Content, "function")
        and then not Contains (Content, "procedure")
        and then not Contains (Content, "type")
      then
         Fail (Path & ": empty write placeholder packages are not allowed");
      end if;

      if Contains (Content, "Original_Path") and then Contains (Content, "Destination_Root &") then
         Fail (Path & ": raw archive path joining to extraction root is not allowed");
      end if;

      if Contains (Path, "/archive/src/")
        and then Contains (Content, "Ada.Streams.Stream_IO.Create")
        and then not Ends_With (Path, "/archive-extraction-execution.adb")
        and then not Ends_With (Path, "/archive-writes-execution.adb")
      then
         Fail (Path & ": file publication must stay in extraction/write execution packages");
      end if;

      if Contains (Path, "/archive/src/")
        and then not Ends_With (Path, "/archive-resource_limits.adb")
        and then
          (Contains (Content, "1024 * 1024")
           or else Contains (Content, "64 * 1024")
           or else Contains (Content, "16 * 1024"))
      then
         Fail (Path & ": resource ceilings must be centralized in Archive.Resource_Limits");
      end if;

      if Ends_With (Path, "/archive-view_snapshots-entry_properties.adb")
        and then not Contains (Content, "Archive.Archives.Capabilities.For_Entry")
      then
         Fail (Path & ": entry property snapshots must consume Archive.Archives.Capabilities");
      end if;

      if Ends_With (Path, "/archive-commands.adb")
        and then not Contains (Content, "Archive.Archives.Formats.Capabilities")
      then
         Fail (Path & ": command availability must consume the format capability registry");
      end if;

      if Ends_With (Path, "/archive-application.adb")
        and then
          (not Contains (Content, "Archive.Application.Windows.Run")
           or else not Contains (Content, "First_Path_Or_Empty"))
      then
         Fail
           (Path
            & ": desktop mode must enter the live window runtime with startup archive paths");
      end if;

      if Ends_With (Path, "/archive-application-windows.adb")
        and then
          (not Contains (Content, "Glfw.Windows.Init")
           or else not Contains (Content, "Guikit.Vulkan.Ensure_Ready")
           or else not Contains (Content, "Guikit.Vulkan.Present_Frame")
           or else not Contains (Content, "Guikit.Vulkan.Wait_For_Events")
           or else not Contains (Content, "Archive.GUI_Runtime.Drain_Operations")
           or else not Contains (Content, "Archive.GUI_Runtime.Start_Open_Archive"))
      then
         Fail
           (Path
            & ": live runtime must own GLFW windowing, guikit Vulkan presentation,"
            & " and operation draining");
      end if;

      if Ends_With (Path, "/archive-tasking-services.ads")
        and then
          (not Contains (Content, "protected type Event_Bridge")
           or else not Contains (Content, "Take_Latest_Progress")
           or else not Contains (Content, "Acknowledge_Wakeup"))
      then
         Fail (Path & ": tasking services must expose the protected event bridge boundary");
      end if;

      if Ends_With (Path, "/archive-tasking-services.adb")
        and then
          (not Contains (Content, "Archive.Tasking.Events.Classify")
           or else not Contains (Content, "Latest_Progress")
           or else not Contains (Content, "Has_Latest_Progress")
           or else not Contains (Content, "Wakeup"))
      then
         Fail (Path & ": tasking services must reject stale events and coalesce progress/wakeups");
      end if;

      if Ends_With (Path, "/archive-archives-opening.adb")
        and then
          (not Contains (Content, "Archive.Model.Begin_Open")
           or else not Contains (Content, "Archive.Source_Monitoring.Fingerprint")
           or else not Contains (Content, "Archive.Archives.Readers.Dispatch.Open_File")
           or else not Contains (Content, "Archive.Model.Publish_Open_Result"))
      then
         Fail (Path & ": archive opening must own source validation, reader dispatch, and model publication");
      end if;

      if Ends_With (Path, "/archive-archives-opening.adb")
        and then Contains (Content, "Ada.Streams.Stream_IO")
      then
         Fail (Path & ": archive opening must use Archive.Archives.Streams instead of direct file reads");
      end if;

      if Ends_With (Path, "/archive-archives-streams.adb")
        and then
          (not Contains (Content, "Ada.Streams.Stream_IO.Read")
           or else not Contains (Content, "Chunk_Size")
           or else not Contains (Content, "Read_Prefix")
           or else not Contains (Content, "Limit_Exceeded"))
      then
         Fail (Path & ": source stream boundary must perform bounded chunked reads and prefix probes");
      end if;

      if Ends_With (Path, "/archive-preview.adb")
        and then
          (Contains (Content, "Generate_Buffer")
           or else not Contains (Content, "Append_Stream_Chunk"))
      then
         Fail (Path & ": preview generation must stay stream-accumulator based");
      end if;

      if Ends_With (Path, "/archive-writes-zip.adb")
        and then
          (Contains (Content, "Write_Bytes (Payload")
           or else not Contains (Content, "Stage_External_Compressed_File")
           or else not Contains (Content, "zip-external-payload")
           or else not Contains (Content, "Copy_File (To_String (Staged), Good)"))
      then
         Fail (Path & ": ZIP external payload writes must stage and stream compressed members");
      end if;

      if Ends_With (Path, "/archive-archives-readers-gzip.adb")
        and then
          (not Contains (Content, "Max_Gzip_Field_Metadata")
           or else not Contains (Content, "Max_Header_Probe")
           or else not Contains (Content, "Archive.Archives.Errors.Limit_Exceeded"))
      then
         Fail (Path & ": gzip reader must expose bounded optional-header metadata limits");
      end if;

      if (Ends_With (Path, "/archive-archives-readers-gzip.adb")
          or else Ends_With (Path, "/archive-archives-readers-zip.adb"))
        and then
          (Contains (Content, "Byte_Array_Access")
           or else Contains (Content, "new Zlib.Byte_Array")
           or else Contains (Content, ".Bytes.all")
           or else Contains (Content, "Index_Buffer")
           or else Contains (Content, "File_Slice_Result")
           or else Contains (Content, "Slice_Bytes"))
      then
         Fail (Path & ": runtime readers must not use buffer-backed indexing compatibility paths");
      end if;

      if Ends_With (Path, "/archive-archives-readers-tar.adb")
        and then
          (Contains (Content, "Index_Buffer")
           or else Contains (Content, "Memory_Source"))
      then
         Fail (Path & ": TAR reader indexing must stay file-backed through tarlib inputs");
      end if;

      if Ends_With (Path, "/archive-archives-opening-tasks.adb")
        and then
          (not Contains (Content, "task body Open_Worker")
           or else not Contains (Content, "Archive.Archives.Opening.Prepare_Path")
           or else not Contains (Content, "Target_Results.Store")
           or else not Contains (Content, "Target_Bridge.Publish")
           or else not Contains (Content, "Open_Completed"))
      then
         Fail (Path & ": open worker must prepare off-thread and publish through the event bridge");
      end if;

      if Ends_With (Path, "/archive-archives-opening-tasks.adb")
        and then Contains (Content, "Archive.Model")
      then
         Fail (Path & ": open worker must not mutate the application model");
      end if;

      if Ends_With (Path, "/archive-operations-opening.adb")
        and then
          (not Contains (Content, "Archive.Model.Begin_Open")
           or else not Contains (Content, "Self.Bridge.Configure")
           or else not Contains (Content, "new Archive.Archives.Opening.Tasks.Open_Worker")
           or else not Contains (Content, "Archive.Archives.Opening.Publish_Prepared")
           or else not Contains (Content, "Self.Bridge.Acknowledge_Wakeup"))
      then
         Fail (Path & ": open operation coordinator must own start, drain, publish, and wakeup lifecycle");
      end if;

      if Ends_With (Path, "/archive-gui_runtime.adb")
        and then
          (not Contains (Content, "Archive.Operations.Opening.Start_Open")
           or else not Contains (Content, "Archive.Operations.Opening.Drain_Events"))
      then
         Fail (Path & ": GUI runtime must route background archive opens through the operation coordinator");
      end if;

      if Ends_With (Path, "/archive-gui_frame.adb")
        and then
          (not Contains (Content, "Guikit.Item_Grid.Calculate_Layout")
           or else not Contains (Content, "Guikit.Item_Grid.Draw_Name_Field")
           or else not Contains (Content, "Guikit.Command_Palette.Build_Frame")
           or else not Contains (Content, "Guikit.Settings_Panel.Build_Frame")
           or else not Contains (Content, "Guikit.List_Panel.Draw_Frame"))
      then
         Fail (Path & ": GUI frame must render primary surfaces through guikit widgets");
      end if;

      if Ends_With (Path, "/archive-settings.adb")
        and then
          (not Contains (Content, "recent_archives=")
           or else not Contains (Content, "Remember_Recent_Archive")
           or else not Contains (Content, "Max_Recent_Items"))
      then
         Fail (Path & ": settings must persist bounded recent archive path data");
      end if;

      if Ends_With (Path, "/archive-ui.ads")
        and then
          (not Contains (Content, "Recent_Archives")
           or else not Contains (Content, "Recent_Count"))
      then
         Fail (Path & ": shell settings snapshot must expose recent archive state");
      end if;

      if Ends_With (Path, "/archive-extraction-plans.adb")
        and then not Contains (Content, "Plan_Relative_Path (Item, Platform)")
      then
         Fail (Path & ": extraction planning must use platform-aware path keys");
      end if;

      if Ends_With (Path, "/archive-extraction-execution.adb")
        and then
          (not Contains (Content, "Archive.Temporary_Resources.Fresh_Sibling_Path")
           or else Contains (Content, "Temp_Nonce_Random")
           or else Contains (Content, "Target & "".archive-tmp""")
           or else Contains (Content, "Target & "".archive-old"""))
      then
         Fail (Path & ": extraction publication must use randomized sibling staging names");
      end if;

      if Ends_With (Path, "/archive-writes-execution.adb")
        and then
          (not Contains (Content, "Archive.Temporary_Resources.Fresh_Sibling_Path")
           or else Contains (Content, "Temp_Nonce_Random")
           or else Contains (Content, "Destination_Path & "".archive-save-""")
           or else Contains (Content, "Destination_Path & "".archive-old"""))
      then
         Fail (Path & ": write publication must use randomized sibling staging names");
      end if;

      if Ends_With (Path, "/archive-temporary_resources.adb")
        and then
          (not Contains (Content, "Temp_Nonce_Random")
           or else not Contains (Content, "Fresh_Sibling_Path")
           or else not Contains (Content, "Under_Root (Root, Candidate)"))
      then
         Fail (Path & ": temporary resources must own randomized sibling allocation");
      end if;

      if Ends_With (Path, "/archive-writes-plans.adb")
        and then not Contains (Content, "Platform_Key")
      then
         Fail (Path & ": write planning must use platform-aware path keys");
      end if;
   end Check_Ada_Source_File;

   procedure Check_Tree (Path : String) is
      Search    : Ada.Directories.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Started   : Boolean := False;
   begin
      if not Ada.Directories.Exists (Path) then
         return;
      end if;

      Ada.Directories.Start_Search
        (Search,
         Directory => Path,
         Pattern   => "*",
         Filter    =>
           [Ada.Directories.Ordinary_File => True,
            Ada.Directories.Directory     => True,
            Ada.Directories.Special_File  => False]);
      Started := True;

      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Dir_Entry);
         declare
            Name : constant String := Ada.Directories.Simple_Name (Dir_Entry);
            Full : constant String := Ada.Directories.Full_Name (Dir_Entry);
         begin
            if Name = "." or else Name = ".." then
               null;
            elsif Ada.Directories.Kind (Dir_Entry) = Ada.Directories.Directory then
               if not Is_Generated_Directory_Name (Name) then
                  Check_Tree (Full);
               end if;
            elsif Is_Script_Name (Name) then
               Fail (Full & ": script tooling is not allowed");
            elsif Has_Shebang (Full) then
               Fail (Full & ": shebang tooling is not allowed");
            elsif Is_Ada_File (Name) then
               Check_Ada_Source_File (Full);
            end if;
         end;
      end loop;

      Ada.Directories.End_Search (Search);
      Started := False;
   exception
      when others =>
         if Started then
            Ada.Directories.End_Search (Search);
         end if;
         raise;
   end Check_Tree;

   procedure Check_Release_Cleanliness_Tree (Path : String) is
      Search    : Ada.Directories.Search_Type;
      Dir_Entry : Ada.Directories.Directory_Entry_Type;
      Started   : Boolean := False;
   begin
      if not Ada.Directories.Exists (Path) then
         return;
      end if;

      Ada.Directories.Start_Search
        (Search,
         Directory => Path,
         Pattern   => "*",
         Filter    =>
           [Ada.Directories.Ordinary_File => True,
            Ada.Directories.Directory     => True,
            Ada.Directories.Special_File  => False]);
      Started := True;

      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Dir_Entry);
         declare
            Name : constant String := Ada.Directories.Simple_Name (Dir_Entry);
            Full : constant String := Ada.Directories.Full_Name (Dir_Entry);
         begin
            if Name = "." or else Name = ".." then
               null;
            elsif Is_Generated_Directory_Name (Name) then
               null;
            elsif Is_Release_Temporary_Artifact_Name (Name) then
               Fail (Full & ": release temporary/staging artifact must not remain in the repository tree");
            elsif Ada.Directories.Kind (Dir_Entry) = Ada.Directories.Directory then
               Check_Release_Cleanliness_Tree (Full);
            end if;
         end;
      end loop;

      Ada.Directories.End_Search (Search);
      Started := False;
   exception
      when others =>
         if Started then
            Ada.Directories.End_Search (Search);
         end if;
         raise;
   end Check_Release_Cleanliness_Tree;

   procedure Check_Release_Cleanliness is
   begin
      Check_Release_Cleanliness_Tree (Root);
   end Check_Release_Cleanliness;

   procedure Check_Architecture is
   begin
      if not Ada.Directories.Exists (Root & "/src/archive-archives-capabilities.ads")
        or else not Ada.Directories.Exists (Root & "/src/archive-archives-capabilities.adb")
      then
         Fail (Root & "/src/archive-archives-capabilities: required capability boundary is missing");
      end if;

      Check_Tree (Root & "/src");
      Check_Tree (Root & "/tests/src");

      declare
         Suite : constant String := To_String (Read_Text_File (Root & "/tests/src/archive_suite-core.adb"));
      begin
         if not Contains (Suite, "extraction security gate") then
            Fail (Root & "/tests/src/archive_suite-core.adb: extraction security gate test is missing");
         elsif not Contains (Suite, "deterministic mutation gate") then
            Fail (Root & "/tests/src/archive_suite-core.adb: deterministic mutation gate test is missing");
         elsif not Contains (Suite, "completion gate format workflows") then
            Fail (Root & "/tests/src/archive_suite-core.adb: completion gate workflow test is missing");
         end if;
      end;

      declare
         CI_Path : constant String := Root & "/.github/workflows/ci.yml";
         CI      : constant String := To_String (Read_Text_File (CI_Path));
      begin
         if CI'Length = 0 then
            Fail (CI_Path & ": CI workflow is missing or empty");
         elsif not Contains (CI, "tests/bin/check_all") then
            Fail (CI_Path & ": CI must delegate to the Ada check_all workflow");
         end if;
      end;
   end Check_Architecture;

   --  What the download packages and installers are made from must be there,
   --  and the icons they ship must be what the drawing gives: an edit to the
   --  SVG without tests/bin/make_icons would ship the old picture on Windows
   --  and macOS only.
   procedure Check_Packaging is
      use type Imagelib.Byte_Array;

      procedure Require (Path : String) is
      begin
         if not Ada.Directories.Exists (Root & "/" & Path) then
            Fail (Root & "/" & Path & ": required packaging input is missing");
         end if;
      end Require;
   begin
      Require ("packaging/INSTALL.md");
      Require ("packaging/linux/archive.desktop");
      Require ("packaging/windows/archive.iss");
      Require ("packaging/windows/archive.rc");
      Require (Archive_Icons.Drawing);
      Require (Archive_Icons.Windows_File);
      Require (Archive_Icons.Mac_File);
      if Archive_Icons.Read (Root & "/" & Archive_Icons.Windows_File) /= Archive_Icons.Windows_Icon (Root) then
         Fail (Root & "/" & Archive_Icons.Windows_File & ": not what " & Archive_Icons.Drawing
               & " gives; run tests/bin/make_icons from the archive root");
      end if;
      if Archive_Icons.Read (Root & "/" & Archive_Icons.Mac_File) /= Archive_Icons.Mac_Icon (Root) then
         Fail (Root & "/" & Archive_Icons.Mac_File & ": not what " & Archive_Icons.Drawing
               & " gives; run tests/bin/make_icons from the archive root");
      end if;
   end Check_Packaging;

   function Catalog_Has_Key (Catalog : String; Key : String) return Boolean is
      Localized_Key : constant String := "en." & Key & " =";
   begin
      return Starts_With (Catalog, Key & "=")
        or else Contains (Catalog, ASCII.LF & Key & "=")
        or else Starts_With (Catalog, Localized_Key)
        or else Contains (Catalog, ASCII.LF & Localized_Key);
   end Catalog_Has_Key;

   procedure Require_Catalog_Key (Catalog : String; Key : String) is
   begin
      if not Catalog_Has_Key (Catalog, Key) then
         Fail (Root & "/share/archive.catalog: missing required key " & Key);
      end if;
   end Require_Catalog_Key;

   procedure Check_Catalogs is
      Catalog_Path : constant String := Root & "/share/archive.catalog";
      Catalog      : constant String := To_String (Read_Text_File (Catalog_Path));
   begin
      if Catalog'Length = 0 then
         Fail (Catalog_Path & ": catalog is missing or empty");
      end if;

      Require_Catalog_Key (Catalog, "application.title");
      Require_Catalog_Key (Catalog, "help.summary");
      Require_Catalog_Key (Catalog, "runtime.backend.headless");
      Require_Catalog_Key (Catalog, "format.tar.name");
      Require_Catalog_Key (Catalog, "format.tar.description");
      Require_Catalog_Key (Catalog, "format.tar.gz.name");
      Require_Catalog_Key (Catalog, "format.tar.gz.description");
      Require_Catalog_Key (Catalog, "format.zip.name");
      Require_Catalog_Key (Catalog, "format.zip.description");
      Require_Catalog_Key (Catalog, "format.gzip.name");
      Require_Catalog_Key (Catalog, "format.gzip.description");
      Require_Catalog_Key (Catalog, "format.7z.name");
      Require_Catalog_Key (Catalog, "format.7z.description");
      Require_Catalog_Key (Catalog, "format.rar.name");
      Require_Catalog_Key (Catalog, "format.rar.description");
      Require_Catalog_Key (Catalog, "format.xz.name");
      Require_Catalog_Key (Catalog, "format.xz.description");
      Require_Catalog_Key (Catalog, "format.bzip2.name");
      Require_Catalog_Key (Catalog, "format.bzip2.description");
      Require_Catalog_Key (Catalog, "format.zstd.name");
      Require_Catalog_Key (Catalog, "format.zstd.description");
      Require_Catalog_Key (Catalog, "format.cab.name");
      Require_Catalog_Key (Catalog, "format.cab.description");
      Require_Catalog_Key (Catalog, "format.cpio.name");
      Require_Catalog_Key (Catalog, "format.cpio.description");
      Require_Catalog_Key (Catalog, "format.iso.name");
      Require_Catalog_Key (Catalog, "format.iso.description");
      Require_Catalog_Key (Catalog, "format.ar.name");
      Require_Catalog_Key (Catalog, "format.ar.description");
      Require_Catalog_Key (Catalog, "format.split_zip.name");
      Require_Catalog_Key (Catalog, "format.split_zip.description");
      Require_Catalog_Key (Catalog, "unavailable.encrypted");
      Require_Catalog_Key (Catalog, "unavailable.unsupported_method");
      Require_Catalog_Key (Catalog, "unavailable.unsafe_path");
      Require_Catalog_Key (Catalog, "unavailable.unsupported_entry_kind");
      Require_Catalog_Key (Catalog, "column.name");
      Require_Catalog_Key (Catalog, "column.type");
      Require_Catalog_Key (Catalog, "column.uncompressed_size");
      Require_Catalog_Key (Catalog, "column.compressed_size");
      Require_Catalog_Key (Catalog, "column.compression_ratio");
      Require_Catalog_Key (Catalog, "column.modified_time");
      Require_Catalog_Key (Catalog, "column.compression_method");
      Require_Catalog_Key (Catalog, "column.archive_position");
      Require_Catalog_Key (Catalog, "column.original_path");
      Require_Catalog_Key (Catalog, "column.owner");
      Require_Catalog_Key (Catalog, "column.group");
      Require_Catalog_Key (Catalog, "column.permissions");
      Require_Catalog_Key (Catalog, "column.integrity");
      Require_Catalog_Key (Catalog, "column.path_safety");
      Require_Catalog_Key (Catalog, "column.link_target");

      for Id in Archive.Commands.Registered_Command_Id loop
         Require_Catalog_Key (Catalog, Archive.Commands.Name_Key (Id));
         Require_Catalog_Key (Catalog, Archive.Commands.Description_Key (Id));
      end loop;
      Require_Catalog_Key (Catalog, "command.unavailable.none");
      Require_Catalog_Key (Catalog, "command.unavailable.no_archive");
      Require_Catalog_Key (Catalog, "command.unavailable.no_selection");
      Require_Catalog_Key (Catalog, "command.unavailable.no_filter");
      Require_Catalog_Key (Catalog, "command.unavailable.no_pending_changes");
      Require_Catalog_Key (Catalog, "command.unavailable.not_ready");
      Require_Catalog_Key (Catalog, "command.unavailable.no_recent_archives");
      Require_Catalog_Key (Catalog, "command.unavailable.unsupported_write_action");
      Require_Catalog_Key (Catalog, "menu.file");
      Require_Catalog_Key (Catalog, "menu.edit");
      Require_Catalog_Key (Catalog, "menu.view");
      Require_Catalog_Key (Catalog, "menu.navigate");
      Require_Catalog_Key (Catalog, "menu.tools");
      Require_Catalog_Key (Catalog, "menu.settings");
      Require_Catalog_Key (Catalog, "menu.application");
      Require_Catalog_Key (Catalog, "ui.region.content");
      Require_Catalog_Key (Catalog, "ui.region.breadcrumb");
      Require_Catalog_Key (Catalog, "ui.region.preview");
      Require_Catalog_Key (Catalog, "ui.region.command_palette");
      Require_Catalog_Key (Catalog, "ui.preview.accessible");
      Require_Catalog_Key (Catalog, "ui.preview.state.none");
      Require_Catalog_Key (Catalog, "ui.preview.state.loading");
      Require_Catalog_Key (Catalog, "ui.preview.state.ready");
      Require_Catalog_Key (Catalog, "ui.preview.state.failed");
      Require_Catalog_Key (Catalog, "ui.preview.truncated");
      Require_Catalog_Key (Catalog, "settings.title");
      Require_Catalog_Key (Catalog, "settings.section.general");
      Require_Catalog_Key (Catalog, "settings.section.layout");
      Require_Catalog_Key (Catalog, "settings.view");
      Require_Catalog_Key (Catalog, "settings.directories_first");
      Require_Catalog_Key (Catalog, "settings.preview_visible");
      Require_Catalog_Key (Catalog, "settings.preview_limit");
      Require_Catalog_Key (Catalog, "settings.toolbar_visible");
      Require_Catalog_Key (Catalog, "settings.status_bar_visible");
      Require_Catalog_Key (Catalog, "settings.status.ready");
      Require_Catalog_Key (Catalog, "ui.view.grid");
      Require_Catalog_Key (Catalog, "ui.view.compact");
      Require_Catalog_Key (Catalog, "ui.view.details");
      Require_Catalog_Key (Catalog, "ui.accessible.grid");
      Require_Catalog_Key (Catalog, "ui.accessible.compact");
      Require_Catalog_Key (Catalog, "ui.accessible.details");
      Require_Catalog_Key (Catalog, "ui.focus.content");
      Require_Catalog_Key (Catalog, "ui.focus.toolbar");
      Require_Catalog_Key (Catalog, "ui.focus.breadcrumb");
      Require_Catalog_Key (Catalog, "ui.focus.preview");
      Require_Catalog_Key (Catalog, "ui.focus.command_palette");
      Require_Catalog_Key (Catalog, "ui.focus.settings");
      Require_Catalog_Key (Catalog, "ui.overlay.none");
      Require_Catalog_Key (Catalog, "ui.overlay.command_palette");
      Require_Catalog_Key (Catalog, "ui.overlay.settings");
      Require_Catalog_Key (Catalog, "entry.kind.file");
      Require_Catalog_Key (Catalog, "entry.kind.directory");
      Require_Catalog_Key (Catalog, "entry.kind.symlink");
      Require_Catalog_Key (Catalog, "entry.kind.hardlink");
      Require_Catalog_Key (Catalog, "entry.kind.unknown");
      Require_Catalog_Key (Catalog, "ui.dialog.none");
      Require_Catalog_Key (Catalog, "ui.dialog.open_archive");
      Require_Catalog_Key (Catalog, "ui.dialog.add_files");
      Require_Catalog_Key (Catalog, "ui.dialog.add_directory");
      Require_Catalog_Key (Catalog, "ui.dialog.replace_file");
      Require_Catalog_Key (Catalog, "ui.dialog.rename_entry");
      Require_Catalog_Key (Catalog, "ui.dialog.extract_destination");
      Require_Catalog_Key (Catalog, "ui.dialog.save_as");
      Require_Catalog_Key (Catalog, "ui.dialog.confirm_close");
      Require_Catalog_Key (Catalog, "ui.dialog.archive_properties");
      Require_Catalog_Key (Catalog, "ui.dialog.entry_properties");
      Require_Catalog_Key (Catalog, "ui.notification.command_unavailable");
      Require_Catalog_Key (Catalog, "ui.notification.open_complete");
      Require_Catalog_Key (Catalog, "ui.notification.open_failed");
      Require_Catalog_Key (Catalog, "ui.notification.save_complete");
      Require_Catalog_Key (Catalog, "ui.notification.save_failed");
      Require_Catalog_Key (Catalog, "ui.notification.copy_complete");
      Require_Catalog_Key (Catalog, "ui.status_bar.accessible");
      Require_Catalog_Key (Catalog, "ui.status.starting");
      Require_Catalog_Key (Catalog, "ui.status.no_archive");
      Require_Catalog_Key (Catalog, "ui.status.opening");
      Require_Catalog_Key (Catalog, "ui.status.ready");
      Require_Catalog_Key (Catalog, "ui.status.dirty");
      Require_Catalog_Key (Catalog, "ui.status.saving");
      Require_Catalog_Key (Catalog, "ui.status.save_failed");
      Require_Catalog_Key (Catalog, "ui.status.warnings");
      Require_Catalog_Key (Catalog, "ui.status.failed");
      Require_Catalog_Key (Catalog, "ui.status.shutting_down");
      Require_Catalog_Key (Catalog, "settings.title");
      Require_Catalog_Key (Catalog, "settings.section.general");
      Require_Catalog_Key (Catalog, "settings.section.layout");
      Require_Catalog_Key (Catalog, "settings.view");
      Require_Catalog_Key (Catalog, "settings.directories_first");
      Require_Catalog_Key (Catalog, "settings.preview_visible");
      Require_Catalog_Key (Catalog, "settings.preview_limit");
      Require_Catalog_Key (Catalog, "settings.per_entry_extraction_limit");
      Require_Catalog_Key (Catalog, "settings.total_extraction_limit");
      Require_Catalog_Key (Catalog, "settings.conflict_policy");
      Require_Catalog_Key (Catalog, "settings.write_conflict_policy");
      Require_Catalog_Key (Catalog, "settings.conflict.ask");
      Require_Catalog_Key (Catalog, "settings.conflict.skip");
      Require_Catalog_Key (Catalog, "settings.conflict.overwrite");
      Require_Catalog_Key (Catalog, "settings.conflict.rename");
      Require_Catalog_Key (Catalog, "settings.link_policy");
      Require_Catalog_Key (Catalog, "settings.link.skip");
      Require_Catalog_Key (Catalog, "settings.link.safe_internal");
      Require_Catalog_Key (Catalog, "settings.show_unsafe_entries");
      Require_Catalog_Key (Catalog, "settings.startup_reopen_recent");
      Require_Catalog_Key (Catalog, "settings.toolbar_visible");
      Require_Catalog_Key (Catalog, "settings.status_bar_visible");
      Require_Catalog_Key (Catalog, "settings.window_maximized");
      Require_Catalog_Key (Catalog, "settings.status.ready");
   end Check_Catalogs;

   --  share/locales, as files checks its own: every catalog is
   --  archive-<locale>.catalog and holds keys of that locale only, each one
   --  the default catalog has and none twice; the fully translated locales
   --  hold every message; and messages' catalog_check finds the default
   --  catalog consistent (the program's name "archive" kept as typed) and
   --  every locale's {arguments} the default's.
   procedure Check_Locale_Catalogs is
      Base_Path : constant String := Root & "/share/archive.catalog";
      Base      : constant String := To_String (Read_Text_File (Base_Path));
      Locales   : constant Project_Tools.Files.Path_List :=
        Project_Tools.Files.List_Tree (Root & "/share/locales", "*.catalog");
      --  The languages files translates in full, and so archive.
      Translated : constant array (1 .. 15) of String (1 .. 2) :=
        ["da", "de", "nl", "fi", "fr", "it", "nb", "sv", "es", "pt", "he", "yi", "ar", "fa", "ur"];
      Tool_Dir  : constant String := Root & "/../messages/tools/catalog_check";
      Tool      : constant String := Tool_Dir & "/bin/catalog_check";

      --  The keys of the default catalog, "key" without "en.".
      function Base_Key_Count return Natural is
         Count : Natural := 0;
      begin
         for Index in Base'First .. Base'Last - 2 loop
            if (Index = Base'First or else Base (Index - 1) = ASCII.LF) and then Base (Index .. Index + 2) = "en." then
               Count := Count + 1;
            end if;
         end loop;
         return Count;
      end Base_Key_Count;

      procedure Check_One (Path : String) is
         Simple  : constant String := Ada.Directories.Simple_Name (Path);
         Content : constant String := To_String (Read_Text_File (Path));
         Prefix  : constant String :=
           (if Simple'Length > 16 and then Simple (Simple'First .. Simple'First + 7) = "archive-"
            then Simple (Simple'First + 8 .. Simple'Last - 8) else "");
         Seen    : Unbounded_String := To_Unbounded_String (String'[1 => ASCII.LF]);
         Count   : Natural := 0;
         First   : Positive := Content'First;
      begin
         if Prefix = "" or else Simple (Simple'Last - 7 .. Simple'Last) /= ".catalog" then
            Fail (Path & ": a locale catalog is named archive-<locale>.catalog");
         end if;
         for Index in Content'Range loop
            if Content (Index) = ASCII.LF then
               declare
                  Line   : constant String := Content (First .. Index - 1);
                  Equals : constant Natural := Ada.Strings.Fixed.Index (Line, " = ");
               begin
                  First := Index + 1;
                  if Line /= "" then
                     if Equals = 0 or else not Starts_With (Line, Prefix & ".") then
                        Fail (Path & ": not a """ & Prefix & ".key = value"" line: " & Line);
                     end if;
                     declare
                        Key : constant String := Line (Line'First + Prefix'Length + 1 .. Equals - 1);
                     begin
                        if not Contains (Base, ASCII.LF & "en." & Key & " = ") then
                           Fail (Path & ": " & Key & " is not a key of share/archive.catalog");
                        elsif Contains (To_String (Seen), ASCII.LF & Key & ASCII.LF) then
                           Fail (Path & ": " & Key & " is given twice");
                        end if;
                        Append (Seen, Key & ASCII.LF);
                        Count := Count + 1;
                     end;
                  end if;
               end;
            end if;
         end loop;
         --  A translated language has every message: --version comes from the
         --  crate's config, so the catalogue has no untranslated version line.
         for Language of Translated loop
            if Prefix = Language and then Count /= Base_Key_Count then
               Fail (Path & ": " & Natural'Image (Count) & " messages of" & Natural'Image (Base_Key_Count));
            end if;
         end loop;
         if Project_Tools.Processes.Run_Status
              (Label   => "catalog_check " & Simple,
               Dir     => Tool_Dir,
               Program => Tool,
               Args    =>
                 GNAT.OS_Lib.Argument_List'
                   [new String'(Path), new String'("--base=" & Base_Path), new String'("--arguments-only")],
               Quiet   => True) /= 0
         then
            Fail (Path & ": its {arguments} differ from share/archive.catalog's (catalog_check)");
         end if;
      end Check_One;
   begin
      Run ("catalog_check build", Tool_Dir, Alr, [new String'("--non-interactive"), new String'("build")]);
      if Project_Tools.Processes.Run_Status
           (Label   => "catalog_check archive.catalog",
            Dir     => Tool_Dir,
            Program => Tool,
            Args    => GNAT.OS_Lib.Argument_List'[new String'(Base_Path), new String'("--verbatim=archive")],
            Quiet   => True) /= 0
      then
         Fail (Base_Path & ": the message catalogue check failed (catalog_check)");
      end if;
      --  Fewer than this and the locales folder is no longer found.
      if Locales'Length < 200 then
         Fail ("share/locales holds" & Natural'Image (Locales'Length) & " catalogs; 203 expected");
      end if;
      for Path of Locales loop
         Check_One (To_String (Path));
      end loop;
      for Language of Translated loop
         if not Ada.Directories.Exists (Root & "/share/locales/archive-" & Language & ".catalog") then
            Fail ("share/locales/archive-" & Language & ".catalog: a translated language is missing");
         end if;
      end loop;
   end Check_Locale_Catalogs;

   procedure Require_Document_Text
     (Relative_Path : String;
      Text          : String)
   is
      Path    : constant String := Root & "/" & Relative_Path;
      Content : constant String := To_String (Read_Text_File (Path));
   begin
      if Content'Length = 0 then
         Fail (Path & ": required documentation is missing or empty");
      elsif not Contains (Content, Text) then
         Fail (Path & ": missing required text: " & Text);
      end if;
   end Require_Document_Text;

   --  The version alire.toml declares: its `version = "..."` line, or ""
   --  when it has none.
   function Manifest_Version return String is
      Content : constant String := To_String (Read_Text_File (Root & "/alire.toml"));
      Key     : constant String := ASCII.LF & "version = """;
      First   : constant Natural := Ada.Strings.Fixed.Index (Content, Key);
   begin
      if First = 0 then
         return "";
      end if;
      declare
         Start : constant Positive := First + Key'Length;
         Stop  : constant Natural := Ada.Strings.Fixed.Index (Content (Start .. Content'Last), """");
      begin
         return (if Stop = 0 then "" else Content (Start .. Stop - 1));
      end;
   end Manifest_Version;

   procedure Forbid_Document_Text
     (Relative_Path : String;
      Text          : String)
   is
      Path    : constant String := Root & "/" & Relative_Path;
      Content : constant String := To_String (Read_Text_File (Path));
   begin
      if Contains (Content, Text) then
         Fail (Path & ": stale forbidden text remains: " & Text);
      end if;
   end Forbid_Document_Text;

   procedure Check_Documentation is
      GUI_Runtime_AI_Marker : constant String :=
        "`Archive.GUI_Runtime`: initialized model/config owner and open-operation owner";
      GUI_Runtime_Scope_Marker : constant String :=
        "`Archive.GUI_Runtime` owns the initialized application model, shell configuration, "
        & "and open operation coordinator";
   begin
      Require_Document_Text
        ("README.md", "docs/PRODUCT_SCOPE.md");
      Require_Document_Text
        ("README.md", "docs/IMPLEMENTATION_PLAN.md");
      Require_Document_Text
        ("README.md", "docs/FORMAT_SUPPORT.md");
      Require_Document_Text
        ("README.md", "Current V1 support");
      Require_Document_Text
        ("README.md", "docs/testing-guide.md");
      Require_Document_Text
        ("README.md", "docs/settings-architecture.md");
      Require_Document_Text
        ("README.md", "docs/package-contracts.md");
      Require_Document_Text
        ("README.md", "tests/bin/check_all");
      Require_Document_Text
        ("README.md", "bin/archive --live-smoke");
      Require_Document_Text
        ("docs/release-guide.md", "tests/bin/release_report --write");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "graphical desktop archive manager");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "current product direction supersedes that limitation");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Required V1 write workflows");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Per-entry command availability is owned by `Archive.Archives.Capabilities`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Resource_Limits`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "platform path models to derive deterministic destination keys");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.UI`");
      Forbid_Document_Text
        ("share/archive.catalog", "read-only archive browser");
      Forbid_Document_Text
        ("share/archive.catalog", "command.unavailable.read_only_archive");
      Forbid_Document_Text
        ("docs/IMPLEMENTATION_PLAN.md", "read-only");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "`Archive.Commands` is the central registry and executor");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "safe archive write planning");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "Startup and shutdown mapping");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "`Files.Model` maps to `Archive.Model`");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "`Files.Settings` maps to `Archive.Settings`");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "`Files.Localization` maps to `Archive.Localization`");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "`Guikit.Settings_Panel`");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "No private `files` package");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "TAR.GZ / TGZ");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "ZIP DEFLATE");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "supported native 7z layouts");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "bounded 7z first-volume reassembly");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "ISO 9660 directory-record indexing");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "bounded stored and MSZIP CAB multi-file folder");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "zlib-backed XZ multi-block LZMA2 decoding");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "zlib-backed XZ multi-block LZMA2 decoding and publication");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "stored Unix AR member indexing, payload streaming, and rewrite publication");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "CPIO newc member indexing, payload streaming, and rewrite publication");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md",
         "bounded stored and MSZIP CAB multi-file folder indexing, payload streaming, "
         & "and stored-cabinet rewrite publication");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md",
         "ISO 9660 directory-record indexing, stored file-extent streaming, "
         & "and flat-image rewrite publication");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "supported ZIP PPMd method 98 bridge decoding and publication");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md",
         "ZIP traditional encrypted stored/DEFLATE/zlib-backed external-method password-backed payload streaming");
      Require_Document_Text
        ("README.md",
         "supported for native zlib-backed Copy, Deflate, BZip2, LZMA, LZMA2, PPMd");
      Require_Document_Text
        ("README.md", "ISO 9660");
      Require_Document_Text
        ("README.md", "CAB stored / MSZIP");
      Require_Document_Text
        ("README.md", "multi-block LZMA2 streams");
      Require_Document_Text
        ("share/archive.catalog", "native zlib-backed layouts");
      Require_Document_Text
        ("share/archive.catalog", "stored directory records and file extents");
      Require_Document_Text
        ("share/archive.catalog", "bounded stored and MSZIP file payloads");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "Save-in-place writes target the currently open archive path");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "TAR parsing, traversal");
      Require_Document_Text
        ("docs/IMPLEMENTATION_PLAN.md", "Phase 4: TAR Adapter Integration");
      Require_Document_Text
        ("docs/IMPLEMENTATION_PLAN.md", "Phase 9: Archive Write Planner And Publisher");
      Require_Document_Text
        ("docs/IMPLEMENTATION_PLAN.md", "Completion Gate");
      Require_Document_Text
        ("docs/IMPLEMENTATION_PLAN.md", "Phase Status Snapshot");
      Require_Document_Text
        ("docs/IMPLEMENTATION_PLAN.md", "`completion gate format workflows`");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Do not write TAR outside `tarlib`");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Do not scatter hard-coded resource ceilings");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.UI`: GUI shell snapshots");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Application.Windows`: live GLFW/Vulkan desktop runtime");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Tasking.Services`: protected worker-to-main-thread event bridge");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Route them through `Archive.Tasking.Services.Event_Bridge`");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Archives.Capabilities`: authoritative per-entry");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Archives.Opening`: source validation");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Archives.Streams`: bounded source-stream boundary");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Production readers should prefer file-backed metadata");
      Forbid_Document_Text
        ("docs/ai-implementation-guide.md", "compatibility helper");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Archives.Opening.Tasks`: native Ada open worker");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Operations.Opening`: application operation coordinator");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Use `Archive.Archives.Opening.Open_Path` for path-based archive opening");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "workers must call `Prepare_Path` and must not mutate `Archive.Model`");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Use `Archive.Operations.Opening.Start_Open` and `Drain_Events`");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.Extraction.Paths`: safe extraction-relative path planning");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "`Archive.GUI_Frame`: converts shell snapshots");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", GUI_Runtime_AI_Marker);
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Runtime callers should use `Archive.GUI_Runtime.Start_Open_Archive`");
      Require_Document_Text
        ("docs/ai-implementation-guide.md",
         "Desktop startup paths must enter through `Archive.Application.Windows.Run`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "focus and overlay snapshots");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", GUI_Runtime_Scope_Marker);
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.GUI_Frame` renders shell snapshots into concrete `guikit` draw");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "content rows are rendered through `Guikit.Item_Grid`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "command palette overlays are rendered through `Guikit.Command_Palette`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "settings overlays are rendered through `Guikit.Settings_Panel`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "preview panels are rendered through `Guikit.List_Panel`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Application.Windows` owns the live desktop boundary");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "bounded `--live-smoke` mode validates the same boundary");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md",
         "Desktop startup archive paths are forwarded into `Archive.GUI_Runtime.Start_Open_Archive`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Tasking.Services.Event_Bridge` is the main-thread event boundary");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "coalesces extraction progress through a latest-value slot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Archives.Opening` owns the source-to-model archive open workflow");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "enters the file-backed reader dispatch boundary");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "metadata slices, and payload streams rather than whole-archive reads");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Archives.Opening.Tasks.Open_Worker` is the native Ada task boundary");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Operations.Opening` coordinates the open operation lifecycle");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Failed replacement opens retain the previous active archive session");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Dialog and notification snapshots are also model-owned");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Keyboard handling is also centralized through `Archive.UI`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "model-owned breadcrumb snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "content projection snapshot containing stable entry IDs");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "model-owned filter and sorting state");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "command palette snapshot with localized command rows");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "focused-entry property snapshots");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "entry-ID selection");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "preview panel snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Navigation commands use model-owned history");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "directory activation navigates");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "actionable focused selection");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "model-owned copy results");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "shell settings snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Settings schema 2 persists stable tokens");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "configured details-column IDs");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "shell verification snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "shell extraction snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "shell write snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Write commands gather required payloads through");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "ready, dirty, saving, and save-failed archive states");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "apply-to-all flag before");
      Require_Document_Text
        ("docs/ai-implementation-guide.md",
         "Application-level write dialog completion must call model-owned typed planning operations");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Settings schema 2 owns write conflict policy");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "resolution records");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "`Archive.Writes.Service` owns app-level save-as publication");
      Require_Document_Text
        ("docs/ai-implementation-guide.md", "Use `Archive.Writes.Service` for save-as publication");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Property commands open model-owned archive and entry property dialogs");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "shell source snapshot");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Lifecycle commands mutate model-owned session/request state");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "duplicate promotion and bounded retention");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Recent archive paths are persisted as stable data, not localized display labels");
      Require_Document_Text
        ("docs/FILES_MAPPING.md", "recent archives persist stable source paths");
      Require_Document_Text
        ("docs/settings-architecture.md", "`Archive.Settings` is the only settings subsystem");
      Require_Document_Text
        ("docs/settings-architecture.md", "Schema 0 and schema 1 inputs migrate");
      Require_Document_Text
        ("docs/settings-architecture.md", "Loading an invalid settings file returns compiled defaults");
      Require_Document_Text
        ("docs/settings-architecture.md", "`tests/fixtures/settings/`");
      Require_Document_Text
        ("docs/package-contracts.md", "`Archive.Commands` is the only user-action executor");
      Require_Document_Text
        ("docs/package-contracts.md", "`Archive.Archives.Readers.Tar` consumes public `tarlib` reader APIs only");
      Require_Document_Text
        ("docs/package-contracts.md", "`Archive.Tasking.Services.Event_Bridge` is the protected worker-to-main");
      Require_Document_Text
        ("docs/package-contracts.md", "Do not parse TAR outside `tarlib`");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Open Recent availability");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "status bar snapshot carries localized lifecycle text");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "public TAR reading and writing surfaces");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "`Tarlib.Readers`");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "`Tarlib.Writers`");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "`Guikit.Item_Grid`");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "Messages.Runtime.Initialize");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "`Project_Tools.Processes`");
      Require_Document_Text
        ("docs/phase-0-dependency-audit.md", "Exact Build And Test Commands");
      Require_Document_Text
        ("docs/check-all-workflow.md", "product-scope documentation validation");
      Require_Document_Text
        ("docs/check-all-workflow.md", "fixture manifest and CRC32 validation");
      Require_Document_Text
        ("docs/check-all-workflow.md", "completion gate format workflow gates");
      Require_Document_Text
        ("docs/check-all-workflow.md", "output publication gating");
      Require_Document_Text
        ("docs/check-all-workflow.md", "malformed/security corpus validation");
      Require_Document_Text
        ("docs/check-all-workflow.md", "release report JSON contract validation");
      Require_Document_Text
        ("docs/release-guide.md", "`packaging/manifest.txt` is the package contents contract");
      Require_Document_Text
        ("docs/release-guide.md", "Unsafe package manifest paths fail the Ada release checks");
      Require_Document_Text
        ("docs/release-guide.md", "aggregate package CRC32 checksum");
      Require_Document_Text
        ("docs/release-guide.md", "Every required release gate from the product scope is represented");
      Require_Document_Text
        ("docs/release-guide.md", "The malformed-input corpus gate is enforced by Ada tooling");
      Require_Document_Text
        ("docs/release-guide.md", "metadata is pinned for release validation");
      Require_Document_Text
        ("docs/release-guide.md", "release builds are enforced by Ada tooling");
      Require_Document_Text
        ("docs/release-guide.md", "integration tests are enforced by Ada tooling");
      Require_Document_Text
        ("docs/release-guide.md", "GNATprove is enforced by Ada tooling");
      Require_Document_Text
        ("docs/release-guide.md", "per-format completion gate workflow");
      Require_Document_Text
        ("docs/release-guide.md", "progress coalescing count invariants");
      Require_Document_Text
        ("docs/release-guide.md", "packaged smoke tests are enforced by Ada tooling");
      Require_Document_Text
        ("docs/release-guide.md", "release cleanliness is enforced by Ada tooling");
      Require_Document_Text
        ("docs/testing-guide.md", "Tests must not require public network access");
      Require_Document_Text
        ("docs/fixture-guide.md", "`tests/fixtures/manifest.txt` is the fixture manifest");
      Require_Document_Text
        ("docs/fixture-guide.md", "`tests/fixtures/corpus.txt` is the malformed/security corpus manifest");
      Require_Document_Text
        ("docs/fixture-guide.md", "path suffix must match the stable fixture ID");
      Require_Document_Text
        ("docs/fixture-guide.md", "Unknown archive corpus inputs fail the Ada release checks");
      Require_Document_Text
        ("docs/fixture-guide.md", "Unknown format corpus inputs fail the Ada release checks");
      Require_Document_Text
        ("docs/fixture-guide.md", "Unknown path corpus classification values fail the Ada release checks");
      Require_Document_Text
        ("docs/fixture-guide.md", "Unknown corpus result values fail the Ada release checks");
      Require_Document_Text
        ("docs/fixture-guide.md", "zip-unsupported-method");
      Require_Document_Text
        ("docs/fixture-guide.md", "zip-encrypted");
      Require_Document_Text
        ("docs/fixture-guide.md", "zip-multi-disk");
      Require_Document_Text
        ("docs/fixture-guide.md", "gzip-bad-trailer");
      Require_Document_Text
        ("docs/fixture-guide.md", "unsupported ZIP compression methods");
      Require_Document_Text
        ("docs/release-guide.md", "CI must delegate to the Ada `tests/bin/check_all` workflow");
      Require_Document_Text
        ("CONTRIBUTING.md", "use `tarlib` for TAR reading and writing");
      --  The changelog has a heading for the version alire.toml declares.
      if Manifest_Version = "" then
         Fail ("alire.toml: no version line");
      else
         Require_Document_Text ("CHANGELOG.md", "## " & Manifest_Version);
      end if;
      Require_Document_Text
        ("README.md", "RAR4 stored archives are supported for browsing, preview, verification, and extraction.");
      Require_Document_Text
        ("README.md", "Supported formats still fail closed for unsupported sublayouts");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "RAR4 stored");
      Require_Document_Text
        ("docs/FORMAT_SUPPORT.md", "Supported formats may still contain unsupported sublayouts");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "RAR4 stored archives are in scope");
      Require_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Supported formats may still contain unsupported sublayouts");

      Forbid_Document_Text
        ("README.md", "read-only graphical desktop archive browser");
      Forbid_Document_Text
        ("README.md", "partial | partial");
      Forbid_Document_Text
        ("README.md", "Planned V1 support");
      Forbid_Document_Text
        ("README.md", "write-only POSIX USTAR library");
      Forbid_Document_Text
        ("README.md", "native zlib-backed subset");
      Forbid_Document_Text
        ("README.md", "supported 7z subset");
      Forbid_Document_Text
        ("README.md", "unsupported ZIP or 7z methods");
      Forbid_Document_Text
        ("README.md", "CAB, ISO, split ZIP");
      Forbid_Document_Text
        ("README.md", "XZ, CAB, split ZIP");
      Forbid_Document_Text
        ("README.md", "RAR, XZ, split ZIP");
      Forbid_Document_Text
        ("README.md", "Recognized but unsupported in V1: RAR,");
      Forbid_Document_Text
        ("README.md", "Recognized but unsupported in V1: RAR" & ASCII.LF);
      Forbid_Document_Text
        ("README.md", "Recognized but unsupported in V1: RAR archives.");
      Forbid_Document_Text
        ("docs/FORMAT_SUPPORT.md", "native zlib-backed subset");
      Forbid_Document_Text
        ("docs/FORMAT_SUPPORT.md", "- CAB");
      Forbid_Document_Text
        ("docs/FORMAT_SUPPORT.md", "- XZ");
      Forbid_Document_Text
        ("docs/FORMAT_SUPPORT.md", "- ISO");
      Forbid_Document_Text
        ("docs/FORMAT_SUPPORT.md", "Recognized but unsupported:");
      Forbid_Document_Text
        ("docs/FORMAT_SUPPORT.md", "outside the native subset");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "supported zlib subset");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "7z subset");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "unsupported ZIP or 7z compression methods");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "CAB," & ASCII.LF & "ISO");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "XZ, CAB");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "RAR, XZ");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Recognized unsupported formats include RAR,");
      Forbid_Document_Text
        ("docs/PRODUCT_SCOPE.md", "Recognized unsupported whole formats include RAR archives.");
      Forbid_Document_Text
        ("docs/ai-implementation-guide.md", "supported native subset");
      Forbid_Document_Text
        ("docs/ai-implementation-guide.md", "has no public reader API");
      Forbid_Document_Text
        ("docs/phase-0-dependency-audit.md", "deterministic USTAR writing only");
   end Check_Documentation;

   function Has_Prefix (Value : String; Prefix : String) return Boolean is
   begin
      return Value'Length >= Prefix'Length
        and then Value (Value'First .. Value'First + Prefix'Length - 1) = Prefix;
   end Has_Prefix;

   function Field_Value (Line : String; Name : String) return String is
      Prefix : constant String := Name & "=";
      Start  : Positive := Line'First;
   begin
      while Start <= Line'Last loop
         while Start <= Line'Last and then Line (Start) = ' ' loop
            Start := Start + 1;
         end loop;

         exit when Start > Line'Last;

         declare
            Finish : Natural := Start;
         begin
            while Finish <= Line'Last and then Line (Finish) /= ' ' loop
               Finish := Finish + 1;
            end loop;

            if Finish > Start
              and then Finish - Start >= Prefix'Length
              and then Line (Start .. Start + Prefix'Length - 1) = Prefix
            then
               return Line (Start + Prefix'Length .. Finish - 1);
            end if;

            Start := Finish + 1;
         end;
      end loop;

      return "";
   end Field_Value;

   function To_Hex8 (Value : Archive.Types.CRC32_Value) return String is
      Hex_Digit : constant String := "0123456789ABCDEF";
      V         : Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Value);
      Result    : String (1 .. 8);
   begin
      for Index in reverse Result'Range loop
         Result (Index) := Hex_Digit (Integer (V mod 16) + 1);
         V := V / 16;
      end loop;

      return Result;
   end To_Hex8;

   function Read_Bytes (Path : String) return Zlib.Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
      Size : constant Natural := Natural (Ada.Directories.Size (Path));
   begin
      if Size = 0 then
         return Result : Zlib.Byte_Array (1 .. 0);
      end if;

      declare
         Raw    : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Size));
         Last   : Ada.Streams.Stream_Element_Offset;
         Result : Zlib.Byte_Array (1 .. Size);
      begin
         Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
         Ada.Streams.Stream_IO.Read (File, Raw, Last);
         Ada.Streams.Stream_IO.Close (File);

         if Natural (Last) /= Size then
            Fail (Path & ": fixture read length mismatch");
         end if;

         for Index in Result'Range loop
            Result (Index) :=
              Zlib.Byte (Raw (Ada.Streams.Stream_Element_Offset (Index)));
         end loop;

         return Result;
      end;
   exception
      when others =>
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         raise;
   end Read_Bytes;

   procedure Write_Bytes (Path : String; Bytes : Zlib.Byte_Array) is
      File : Ada.Streams.Stream_IO.File_Type;
      Data : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Bytes'Length));
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      for Index in Bytes'Range loop
         Data (Ada.Streams.Stream_Element_Offset (Index - Bytes'First + 1)) :=
           Ada.Streams.Stream_Element (Bytes (Index));
      end loop;
      Ada.Streams.Stream_IO.Create (File, Ada.Streams.Stream_IO.Out_File, Path);
      Ada.Streams.Stream_IO.Write (File, Data);
      Ada.Streams.Stream_IO.Close (File);
   end Write_Bytes;

   type Standalone_File_Encoder is access procedure
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Zlib.Status_Code);

   function Generated_By_File_Encoder
     (Payload : Zlib.Byte_Array;
      Stem    : String;
      Encoder : Standalone_File_Encoder)
      return Zlib.Byte_Array
   is
      Input_Path  : constant String := Tests & "/obj/" & Stem & ".plain";
      Output_Path : constant String := Tests & "/obj/" & Stem & ".encoded";
      Status      : Zlib.Status_Code := Zlib.Ok;
   begin
      Write_Bytes (Input_Path, Payload);
      Encoder.all (Input_Path, Output_Path, Payload'Length, Status);
      if Status /= Zlib.Ok then
         Fail ("generated " & Stem & " fixture failed");
      end if;

      declare
         Result : constant Zlib.Byte_Array := Read_Bytes (Output_Path);
      begin
         if Ada.Directories.Exists (Input_Path) then
            Ada.Directories.Delete_File (Input_Path);
         end if;
         if Ada.Directories.Exists (Output_Path) then
            Ada.Directories.Delete_File (Output_Path);
         end if;
         return Result;
      end;
   exception
      when others =>
         if Ada.Directories.Exists (Input_Path) then
            Ada.Directories.Delete_File (Input_Path);
         end if;
         if Ada.Directories.Exists (Output_Path) then
            Ada.Directories.Delete_File (Output_Path);
         end if;
         raise;
   end Generated_By_File_Encoder;

   function CRC32_Compute (Bytes : Zlib.Byte_Array) return Archive.Types.CRC32_Value is
      State : Archive.Verification.CRC32.CRC32_State := Archive.Verification.CRC32.Initial;
   begin
      Archive.Verification.CRC32.Update (State, Bytes);
      return Archive.Verification.CRC32.Final (State);
   end CRC32_Compute;

   type File_CRC_Result is record
      Bytes : Natural := 0;
      CRC   : Archive.Types.CRC32_Value := 0;
   end record;

   function Compute_File_CRC32 (Path : String) return File_CRC_Result is
      Chunk_Size : constant Ada.Streams.Stream_Element_Count := 8_192;
      File       : Ada.Streams.Stream_IO.File_Type;
      State      : Archive.Verification.CRC32.CRC32_State :=
        Archive.Verification.CRC32.Initial;
      Total      : Natural := 0;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      while not Ada.Streams.Stream_IO.End_Of_File (File) loop
         declare
            Raw  : Ada.Streams.Stream_Element_Array (1 .. Chunk_Size);
            Last : Ada.Streams.Stream_Element_Offset;
         begin
            Ada.Streams.Stream_IO.Read (File, Raw, Last);
            if Last >= Raw'First then
               declare
                  Count : constant Natural := Natural (Last - Raw'First + 1);
                  Chunk : Zlib.Byte_Array (1 .. Count);
               begin
                  for Index in Chunk'Range loop
                     Chunk (Index) :=
                       Zlib.Byte
                         (Raw
                            (Raw'First
                             + Ada.Streams.Stream_Element_Offset (Index - 1)));
                  end loop;

                  Archive.Verification.CRC32.Update (State, Chunk);
                  Total := Total + Count;
               end;
            end if;
         end;
      end loop;
      Ada.Streams.Stream_IO.Close (File);

      return (Bytes => Total, CRC => Archive.Verification.CRC32.Final (State));
   exception
      when others =>
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         raise;
   end Compute_File_CRC32;

   function Fixture_Path
     (Name  : String;
      Bytes : Zlib.Byte_Array)
      return String
   is
      Path : constant String := Root & "/obj/check-all-byte-api/" & Name;
   begin
      Write_Bytes (Path, Bytes);
      return Path;
   end Fixture_Path;

   function Detect_Bytes
     (Bytes : Zlib.Byte_Array)
      return Archive.Archives.Formats.Detection_Result
   is
   begin
      return Archive.Archives.Formats.Detect_File
        (Fixture_Path ("detect.bin", Bytes));
   end Detect_Bytes;

   function Open_Dispatch
     (Bytes       : Zlib.Byte_Array;
      Source_Name : String := "")
      return Archive.Archives.Readers.Dispatch.Open_Result
   is
      Path : constant String := Fixture_Path
        ((if Source_Name'Length > 0 then Source_Name else "dispatch.bin"), Bytes);
   begin
      return Archive.Archives.Readers.Dispatch.Open_File
        (Path, Source_Name => Source_Name);
   end Open_Dispatch;

   type Memory_Tar_Sink is limited new Tarlib.Outputs.Output_Sink with record
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 8_192) := [others => 0];
      Length : Ada.Streams.Stream_Element_Offset := 0;
   end record;

   overriding procedure Write
     (Sink   : in out Memory_Tar_Sink;
      Data   : Ada.Streams.Stream_Element_Array;
      Result : out Tarlib.Errors.Status)
   is
   begin
      if Sink.Length + Ada.Streams.Stream_Element_Offset (Data'Length) > Sink.Buffer'Last then
         Result := (Code => Tarlib.Errors.Output_Failure);
         return;
      end if;

      for Index in Data'Range loop
         Sink.Length := Sink.Length + Ada.Streams.Stream_Element_Offset (1);
         Sink.Buffer (Sink.Length) := Data (Index);
      end loop;
      Result := Tarlib.Errors.OK;
   end Write;

   function Tar_Sink_Bytes (Sink : Memory_Tar_Sink) return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (1 .. Natural (Sink.Length));
   begin
      for Index in Result'Range loop
         Result (Index) := Zlib.Byte (Sink.Buffer (Ada.Streams.Stream_Element_Offset (Index)));
      end loop;
      return Result;
   end Tar_Sink_Bytes;

   procedure Put16 (Bytes : in out Zlib.Byte_Array; Offset : Natural; Value : Natural) is
   begin
      Bytes (Bytes'First + Offset) := Zlib.Byte (Value mod 256);
      Bytes (Bytes'First + Offset + 1) := Zlib.Byte ((Value / 256) mod 256);
   end Put16;

   procedure Put32_U
     (Bytes  : in out Zlib.Byte_Array;
      Offset : Natural;
      Value  : Interfaces.Unsigned_32)
   is
      V : Interfaces.Unsigned_32 := Value;
   begin
      for I in 0 .. 3 loop
         Bytes (Bytes'First + Offset + I) := Zlib.Byte (V mod 256);
         V := V / 256;
      end loop;
   end Put32_U;

   procedure Put32 (Bytes : in out Zlib.Byte_Array; Offset : Natural; Value : Natural) is
   begin
      Put32_U (Bytes, Offset, Interfaces.Unsigned_32 (Value));
   end Put32;

   procedure Put64_U
     (Bytes  : in out Zlib.Byte_Array;
      Offset : Natural;
      Value  : Interfaces.Unsigned_64)
   is
      V : Interfaces.Unsigned_64 := Value;
   begin
      for I in 0 .. 7 loop
         Bytes (Bytes'First + Offset + I) := Zlib.Byte (V mod 256);
         V := V / 256;
      end loop;
   end Put64_U;

   procedure Put_Text (Bytes : in out Zlib.Byte_Array; Offset : Natural; Text : String) is
   begin
      for Index in Text'Range loop
         Bytes (Bytes'First + Offset + Index - Text'First) :=
           Zlib.Byte (Character'Pos (Text (Index)));
      end loop;
   end Put_Text;

   function Payload_ABC return Zlib.Byte_Array is
     ([1 => Zlib.Byte (Character'Pos ('a')),
       2 => Zlib.Byte (Character'Pos ('b')),
       3 => Zlib.Byte (Character'Pos ('c'))]);

   function CRC32_String (Text : String) return Interfaces.Unsigned_32 is
      Bytes : Zlib.Byte_Array (1 .. Text'Length);
      State : Archive.Verification.CRC32.CRC32_State :=
        Archive.Verification.CRC32.Initial;
   begin
      for Index in Text'Range loop
         Bytes (Bytes'First + Index - Text'First) :=
           Zlib.Byte (Character'Pos (Text (Index)));
      end loop;
      Archive.Verification.CRC32.Update (State, Bytes);
      return Interfaces.Unsigned_32 (Archive.Verification.CRC32.Final (State));
   end CRC32_String;

   function Generated_Tar return Zlib.Byte_Array is
      Sink   : aliased Memory_Tar_Sink;
      Writer : Tarlib.Writers.Writer;
      Status : Tarlib.Errors.Status;
      Data   : constant Ada.Streams.Stream_Element_Array :=
        [1 => Ada.Streams.Stream_Element (Character'Pos ('o')),
         2 => Ada.Streams.Stream_Element (Character'Pos ('k'))];
   begin
      Tarlib.Writers.Initialize (Writer, Sink, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated TAR fixture writer initialization failed");
      end if;
      Tarlib.Writers.Begin_File
        (Writer, "docs/readme.txt", Tarlib.Byte_Count (Data'Length), Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated TAR fixture entry start failed");
      end if;
      Tarlib.Writers.Write (Writer, Data, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated TAR fixture payload write failed");
      end if;
      Tarlib.Writers.End_Entry (Writer, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated TAR fixture entry end failed");
      end if;
      Tarlib.Writers.Finish (Writer, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated TAR fixture finish failed");
      end if;
      return Tar_Sink_Bytes (Sink);
   end Generated_Tar;

   function Generated_Tar_Duplicate_Path return Zlib.Byte_Array is
      Sink   : aliased Memory_Tar_Sink;
      Writer : Tarlib.Writers.Writer;
      Status : Tarlib.Errors.Status;
      One    : constant Ada.Streams.Stream_Element_Array :=
        [1 => Ada.Streams.Stream_Element (Character'Pos ('1'))];
      Two    : constant Ada.Streams.Stream_Element_Array :=
        [1 => Ada.Streams.Stream_Element (Character'Pos ('2'))];
   begin
      Tarlib.Writers.Initialize (Writer, Sink, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR fixture writer initialization failed");
      end if;

      Tarlib.Writers.Begin_File
        (Writer, "dup.txt", Tarlib.Byte_Count (One'Length), Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR first entry start failed");
      end if;
      Tarlib.Writers.Write (Writer, One, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR first payload write failed");
      end if;
      Tarlib.Writers.End_Entry (Writer, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR first entry end failed");
      end if;

      Tarlib.Writers.Begin_File
        (Writer, "dup.txt", Tarlib.Byte_Count (Two'Length), Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR second entry start failed");
      end if;
      Tarlib.Writers.Write (Writer, Two, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR second payload write failed");
      end if;
      Tarlib.Writers.End_Entry (Writer, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR second entry end failed");
      end if;

      Tarlib.Writers.Finish (Writer, Status);
      if Status.Code /= Tarlib.Errors.Success then
         Fail ("generated duplicate TAR fixture finish failed");
      end if;
      return Tar_Sink_Bytes (Sink);
   end Generated_Tar_Duplicate_Path;

   function Generated_Cab (Compression : Natural) return Zlib.Byte_Array is
      Name    : constant String := "a.txt";
      Payload : constant Zlib.Byte_Array := Payload_ABC;
      Bytes   : Zlib.Byte_Array (1 .. 74 + Payload'Length) := [others => 0];
   begin
      Put_Text (Bytes, 0, "MSCF");
      Put32 (Bytes, 8, Bytes'Length);
      Put32 (Bytes, 16, 44);
      Put16 (Bytes, 26, 1);
      Put16 (Bytes, 28, 1);
      Put32 (Bytes, 36, 66);
      Put16 (Bytes, 40, 1);
      Put16 (Bytes, 42, Compression);
      Put32 (Bytes, 44, Payload'Length);
      Put16 (Bytes, 52, 0);
      Put_Text (Bytes, 60, Name & Character'Val (0));
      Put16 (Bytes, 70, Payload'Length);
      Put16 (Bytes, 72, Payload'Length);
      for Index in Payload'Range loop
         Bytes (Bytes'First + 74 + Index - Payload'First) := Payload (Index);
      end loop;
      return Bytes;
   end Generated_Cab;

   function Generated_Cab_MSZIP return Zlib.Byte_Array is
      Name : constant String := "a.txt";
      Plain : constant Zlib.Byte_Array := Payload_ABC;
      Status : Zlib.Status_Code := Zlib.Ok;
      Deflated : constant Zlib.Byte_Array :=
        Zlib.Deflate_Raw (Plain, Zlib.Fixed, Status);
      Payload : Zlib.Byte_Array (1 .. Deflated'Length + 2);
      Bytes : Zlib.Byte_Array (1 .. 74 + Payload'Length) := [others => 0];
   begin
      if Status /= Zlib.Ok then
         Fail ("generated CAB MSZIP fixture failed");
      end if;

      Payload (1) := Zlib.Byte (Character'Pos ('C'));
      Payload (2) := Zlib.Byte (Character'Pos ('K'));
      for Index in Deflated'Range loop
         Payload (Index + 2) := Deflated (Index);
      end loop;

      Put_Text (Bytes, 0, "MSCF");
      Put32 (Bytes, 8, Bytes'Length);
      Put32 (Bytes, 16, 44);
      Put16 (Bytes, 26, 1);
      Put16 (Bytes, 28, 1);
      Put32 (Bytes, 36, 66);
      Put16 (Bytes, 40, 1);
      Put16 (Bytes, 42, 1);
      Put32 (Bytes, 44, Plain'Length);
      Put16 (Bytes, 52, 0);
      Put_Text (Bytes, 60, Name & Character'Val (0));
      Put16 (Bytes, 70, Payload'Length);
      Put16 (Bytes, 72, Plain'Length);
      for Index in Payload'Range loop
         Bytes (Bytes'First + 74 + Index - Payload'First) := Payload (Index);
      end loop;
      return Bytes;
   end Generated_Cab_MSZIP;

   function Generated_Ar return Zlib.Byte_Array is
      Bytes : Zlib.Byte_Array (1 .. 72) :=
        [others => Zlib.Byte (Character'Pos (' '))];
   begin
      Put_Text (Bytes, 0, "!<arch>" & ASCII.LF);
      Put_Text (Bytes, 8, "a.txt/");
      Put_Text (Bytes, 24, "0");
      Put_Text (Bytes, 36, "0");
      Put_Text (Bytes, 42, "0");
      Put_Text (Bytes, 48, "100644");
      Put_Text (Bytes, 56, "3");
      Put_Text (Bytes, 66, "`" & ASCII.LF);
      Put_Text (Bytes, 68, "abc");
      Bytes (72) := Zlib.Byte (Character'Pos (ASCII.LF));
      return Bytes;
   end Generated_Ar;

   function Generated_Cpio return Zlib.Byte_Array is
      Header_Length : constant Natural := 110;
      Name : constant String := "a.txt" & Character'Val (0);
      Payload : constant String := "abc";
      Trailer : constant String := "TRAILER!!!" & Character'Val (0);
      Data_Offset : constant Natural := ((Header_Length + Name'Length + 3) / 4) * 4;
      Trailer_Offset : constant Natural := ((Data_Offset + Payload'Length + 3) / 4) * 4;
      Total : constant Natural :=
        ((Trailer_Offset + Header_Length + Trailer'Length + 3) / 4) * 4;
      Bytes : Zlib.Byte_Array (1 .. Total) := [others => 0];

      procedure Put_Hex8 (Offset : Natural; Value : Natural) is
         Hex : constant String := "0123456789ABCDEF";
         Work : Natural := Value;
         Text : String (1 .. 8) := [others => '0'];
      begin
         for Pos in reverse Text'Range loop
            Text (Pos) := Hex (Hex'First + Work mod 16);
            Work := Work / 16;
         end loop;
         Put_Text (Bytes, Offset, Text);
      end Put_Hex8;

      procedure Put_Header
        (Offset : Natural;
         Name_Length : Natural;
         File_Size : Natural;
         Mode : Natural)
      is
      begin
         Put_Text (Bytes, Offset, "070701");
         Put_Hex8 (Offset + 6, 1);
         Put_Hex8 (Offset + 14, Mode);
         Put_Hex8 (Offset + 22, 0);
         Put_Hex8 (Offset + 30, 0);
         Put_Hex8 (Offset + 38, 1);
         Put_Hex8 (Offset + 46, 0);
         Put_Hex8 (Offset + 54, File_Size);
         Put_Hex8 (Offset + 62, 0);
         Put_Hex8 (Offset + 70, 0);
         Put_Hex8 (Offset + 78, 0);
         Put_Hex8 (Offset + 86, 0);
         Put_Hex8 (Offset + 94, Name_Length);
         Put_Hex8 (Offset + 102, 0);
      end Put_Header;
   begin
      Put_Header (0, Name'Length, Payload'Length, 16#0000_81A4#);
      Put_Text (Bytes, Header_Length, Name);
      Put_Text (Bytes, Data_Offset, Payload);
      Put_Header (Trailer_Offset, Trailer'Length, 0, 0);
      Put_Text (Bytes, Trailer_Offset + Header_Length, Trailer);
      return Bytes;
   end Generated_Cpio;

   function Generated_Iso return Zlib.Byte_Array is
      Total       : constant Natural := 24 * 2_048;
      PVD         : constant Natural := 16 * 2_048;
      Root_Sector : constant Natural := 20;
      File_Sector : constant Natural := 21;
      Bytes       : Zlib.Byte_Array (1 .. Total) := [others => 0];

      procedure Put_Both32 (Offset : Natural; Value : Natural) is
      begin
         Put32 (Bytes, Offset, Value);
         Bytes (Bytes'First + Offset + 4) :=
           Zlib.Byte ((Value / 16_777_216) mod 256);
         Bytes (Bytes'First + Offset + 5) :=
           Zlib.Byte ((Value / 65_536) mod 256);
         Bytes (Bytes'First + Offset + 6) :=
           Zlib.Byte ((Value / 256) mod 256);
         Bytes (Bytes'First + Offset + 7) := Zlib.Byte (Value mod 256);
      end Put_Both32;

      procedure Put_Both16 (Offset : Natural; Value : Natural) is
      begin
         Put16 (Bytes, Offset, Value);
         Bytes (Bytes'First + Offset + 2) := Zlib.Byte ((Value / 256) mod 256);
         Bytes (Bytes'First + Offset + 3) := Zlib.Byte (Value mod 256);
      end Put_Both16;

      procedure Put_Record
        (Offset : Natural;
         Name   : String;
         Extent : Natural;
         Size   : Natural;
         Is_Dir : Boolean)
      is
         Name_Length : constant Natural := Name'Length;
         Length      : constant Natural :=
           33 + Name_Length + (if Name_Length mod 2 = 0 then 1 else 0);
      begin
         Bytes (Bytes'First + Offset) := Zlib.Byte (Length);
         Bytes (Bytes'First + Offset + 1) := 0;
         Put_Both32 (Offset + 2, Extent);
         Put_Both32 (Offset + 10, Size);
         Bytes (Bytes'First + Offset + 25) := (if Is_Dir then 2 else 0);
         Bytes (Bytes'First + Offset + 26) := 0;
         Bytes (Bytes'First + Offset + 27) := 0;
         Put_Both16 (Offset + 28, 1);
         Bytes (Bytes'First + Offset + 32) := Zlib.Byte (Name_Length);
         Put_Text (Bytes, Offset + 33, Name);
      end Put_Record;
   begin
      Bytes (Bytes'First + PVD) := 1;
      Put_Text (Bytes, PVD + 1, "CD001");
      Bytes (Bytes'First + PVD + 6) := 1;
      Put_Record (PVD + 156, [1 => Character'Val (0)], Root_Sector, 2_048, True);

      Put_Record (Root_Sector * 2_048, [1 => Character'Val (0)], Root_Sector, 2_048, True);
      Put_Record (Root_Sector * 2_048 + 34, [1 => Character'Val (1)], Root_Sector, 2_048, True);
      Put_Record (Root_Sector * 2_048 + 68, "A.TXT;1", File_Sector, 3, False);
      Put_Text (Bytes, File_Sector * 2_048, "abc");
      return Bytes;
   end Generated_Iso;

   --  Zlib.XZ_LZMA2_File with its settings left as they are.
   procedure Encode_XZ_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Zlib.Status_Code) is
   begin
      Zlib.XZ_LZMA2_File (Input_Path, Output_Path, Max_Input_Bytes, Status);
   end Encode_XZ_File;

   function Generated_Xz_Unsupported_Check return Zlib.Byte_Array is
      Result : Zlib.Byte_Array :=
        Generated_By_File_Encoder
          (Payload_ABC, "xz-unsupported-check", Encode_XZ_File'Access);
      Header_Flags : Zlib.Byte_Array (1 .. 2);
      Footer_First : Natural;
   begin
      --  A check no revision of the format assigns (10 is SHA-256).
      Result (Result'First + 7) := 15;
      Header_Flags (1) := Result (Result'First + 6);
      Header_Flags (2) := Result (Result'First + 7);
      Put32_U
        (Result,
         8,
         Interfaces.Unsigned_32 (CRC32_Compute (Header_Flags)));

      Footer_First := Result'Last - 11;
      Result (Footer_First + 9) := 15;
      Put32_U
        (Result,
         Footer_First - Result'First,
         Interfaces.Unsigned_32
           (CRC32_Compute (Result (Footer_First + 4 .. Footer_First + 9))));

      return Result;
   end Generated_Xz_Unsupported_Check;

   function Generated_Xz return Zlib.Byte_Array is
   begin
      return
        Generated_By_File_Encoder
          (Payload_ABC, "xz", Encode_XZ_File'Access);
   end Generated_Xz;

   function Generated_BZip2 return Zlib.Byte_Array is
   begin
      return
        Generated_By_File_Encoder
          (Payload_ABC, "bzip2", Zlib.BZip2_File'Access);
   end Generated_BZip2;

   function Generated_Zstd return Zlib.Byte_Array is
   begin
      return
        Generated_By_File_Encoder
          (Payload_ABC, "zstd", Zlib.Zstd_File'Access);
   end Generated_Zstd;

   function Generated_Seven_Zip return Zlib.Byte_Array is
      Status : Zlib.Status_Code := Zlib.Ok;
      Result : constant Zlib.Byte_Array :=
        Zlib.Seven_Zip_Stored (Payload_ABC, "payload.bin", Status);
   begin
      if Status /= Zlib.Ok then
         Fail ("generated 7z fixture failed");
      end if;
      return Result;
   end Generated_Seven_Zip;

   function Generated_Seven_Zip_Encrypted return Zlib.Byte_Array is
   begin
      return
        [16#37#, 16#7A#, 16#BC#, 16#AF#, 16#27#, 16#1C#, 16#00#, 16#04#,
         16#56#, 16#B1#, 16#C1#, 16#DA#, 16#10#, 16#00#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#, 16#73#, 16#00#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#, 16#F2#, 16#36#, 16#A6#, 16#CC#,
         16#E0#, 16#A9#, 16#C3#, 16#B4#, 16#22#, 16#91#, 16#7D#, 16#29#,
         16#EC#, 16#73#, 16#4C#, 16#DA#, 16#B7#, 16#02#, 16#C5#, 16#AF#,
         16#01#, 16#04#, 16#06#, 16#00#, 16#01#, 16#09#, 16#10#, 16#00#,
         16#07#, 16#0B#, 16#01#, 16#00#, 16#02#, 16#24#, 16#06#, 16#F1#,
         16#07#, 16#01#, 16#12#, 16#53#, 16#0F#, 16#90#, 16#61#, 16#89#,
         16#94#, 16#98#, 16#E7#, 16#19#, 16#88#, 16#98#, 16#0D#, 16#3B#,
         16#27#, 16#01#, 16#0F#, 16#42#, 16#12#, 16#23#, 16#03#, 16#01#,
         16#01#, 16#05#, 16#5D#, 16#00#, 16#00#, 16#80#, 16#00#, 16#01#,
         16#00#, 16#0C#, 16#08#, 16#03#, 16#00#, 16#08#, 16#0D#, 16#01#,
         16#0A#, 16#01#, 16#C2#, 16#41#, 16#24#, 16#35#, 16#00#, 16#00#,
         16#05#, 16#01#, 16#11#, 16#19#, 16#00#, 16#70#, 16#00#, 16#61#,
         16#00#, 16#79#, 16#00#, 16#6C#, 16#00#, 16#6F#, 16#00#, 16#61#,
         16#00#, 16#64#, 16#00#, 16#2E#, 16#00#, 16#74#, 16#00#, 16#78#,
         16#00#, 16#74#, 16#00#, 16#00#, 16#00#, 16#14#, 16#0A#, 16#01#,
         16#00#, 16#F4#, 16#24#, 16#0E#, 16#C7#, 16#2B#, 16#1D#, 16#DD#,
         16#01#, 16#15#, 16#06#, 16#01#, 16#00#, 16#20#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#];
   end Generated_Seven_Zip_Encrypted;

   function Generated_Rar_Unsupported return Zlib.Byte_Array is
   begin
      return
        [16#52#, 16#61#, 16#72#, 16#21#, 16#1A#, 16#07#, 16#00#,
         16#CF#, 16#90#, 16#73#, 16#00#, 16#00#, 16#0D#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#, 16#00#, 16#00#];
   end Generated_Rar_Unsupported;

   function Generated_Rar4_File
     (Method : Natural := 16#30#;
      Flags  : Natural := 0)
      return Zlib.Byte_Array
   is
      Name    : constant String := "payload.txt";
      Payload : constant Zlib.Byte_Array := [16#6F#, 16#6B#];
      Total   : constant Natural := 72;
      Header_Size : constant Natural := 7 + 25 + Name'Length;
      Bytes   : Zlib.Byte_Array (1 .. Total) := [others => 0];
      Main_Offset : constant Natural := 7;
      File_Offset : constant Natural := 20;
      Data_Offset : constant Natural := File_Offset + Header_Size;
      End_Offset  : constant Natural := Data_Offset + Payload'Length;
   begin
      Bytes (1 .. 7) := [16#52#, 16#61#, 16#72#, 16#21#, 16#1A#, 16#07#, 16#00#];

      Bytes (Bytes'First + Main_Offset + 2) := 16#73#;
      Put16 (Bytes, Main_Offset + 5, 13);

      Bytes (Bytes'First + File_Offset + 2) := 16#74#;
      Put16 (Bytes, File_Offset + 3, Flags);
      Put16 (Bytes, File_Offset + 5, Header_Size);
      Put32 (Bytes, File_Offset + 7, Payload'Length);
      Put32 (Bytes, File_Offset + 11, Payload'Length);
      Bytes (Bytes'First + File_Offset + 15) := 3;
      Put32_U
        (Bytes,
         File_Offset + 16,
         Interfaces.Unsigned_32 (CRC32_Compute (Payload)));
      Bytes (Bytes'First + File_Offset + 24) := 20;
      Bytes (Bytes'First + File_Offset + 25) := Zlib.Byte (Method);
      Put16 (Bytes, File_Offset + 26, Name'Length);
      Put16 (Bytes, File_Offset + 28, 16#20#);
      Put_Text (Bytes, File_Offset + 32, Name);
      for Index in Payload'Range loop
         Bytes (Bytes'First + Data_Offset + Index - Payload'First) := Payload (Index);
      end loop;

      Bytes (Bytes'First + End_Offset + 2) := 16#7B#;
      Put16 (Bytes, End_Offset + 5, 7);
      return Bytes;
   end Generated_Rar4_File;

   function Generated_Rar_Stored return Zlib.Byte_Array is
   begin
      return Generated_Rar4_File;
   end Generated_Rar_Stored;

   function Generated_Rar_Compressed_Method return Zlib.Byte_Array is
   begin
      return Generated_Rar4_File (Method => 16#31#);
   end Generated_Rar_Compressed_Method;

   function Generated_Rar_Encrypted return Zlib.Byte_Array is
   begin
      return Generated_Rar4_File (Flags => 16#0004#);
   end Generated_Rar_Encrypted;

   function Generated_Rar5_Unsupported return Zlib.Byte_Array is
   begin
      return
        [16#52#, 16#61#, 16#72#, 16#21#, 16#1A#, 16#07#, 16#01#, 16#00#,
         16#00#, 16#00#, 16#01#, 16#00#, 16#00#, 16#00#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#];
   end Generated_Rar5_Unsupported;

   function Generated_Split_Zip_Unsupported return Zlib.Byte_Array is
   begin
      return [16#50#, 16#4B#, 16#07#, 16#08#, 16#00#, 16#00#, 16#00#, 16#00#];
   end Generated_Split_Zip_Unsupported;

   function Generated_Gzip return Zlib.Byte_Array is
      Status : Zlib.Status_Code;
      Result : constant Zlib.Byte_Array := Zlib.GZip (Payload_ABC, Zlib.Fixed, Status);
   begin
      if Status /= Zlib.Ok then
         Fail ("generated gzip fixture failed");
      end if;
      return Result;
   end Generated_Gzip;

   function Generated_Gzip_Empty return Zlib.Byte_Array is
      Status : Zlib.Status_Code;
      Empty  : constant Zlib.Byte_Array (1 .. 0) := [];
      Result : constant Zlib.Byte_Array := Zlib.GZip (Empty, Zlib.Fixed, Status);
   begin
      if Status /= Zlib.Ok then
         Fail ("generated empty gzip fixture failed");
      end if;
      return Result;
   end Generated_Gzip_Empty;

   function Generated_Gzip_Bad_Header_CRC return Zlib.Byte_Array is
      Base   : constant Zlib.Byte_Array := Generated_Gzip;
      Result : Zlib.Byte_Array (1 .. Base'Length + 2);
   begin
      for Offset in 0 .. 9 loop
         Result (Result'First + Offset) := Base (Base'First + Offset);
      end loop;
      Result (Result'First + 3) :=
        Zlib.Byte (Natural (Result (Result'First + 3)) + 16#02#);
      Result (Result'First + 10) := 0;
      Result (Result'First + 11) := 0;
      for Offset in 10 .. Base'Length - 1 loop
         Result (Result'First + Offset + 2) := Base (Base'First + Offset);
      end loop;
      return Result;
   end Generated_Gzip_Bad_Header_CRC;

   function Generated_Gzip_Bad_Trailer return Zlib.Byte_Array is
      Result : Zlib.Byte_Array := Generated_Gzip;
   begin
      if Result'Length >= 8 then
         Result (Result'Last - 7) := 0;
         Result (Result'Last - 6) := 0;
         Result (Result'Last - 5) := 0;
         Result (Result'Last - 4) := 0;
      end if;
      return Result;
   end Generated_Gzip_Bad_Trailer;

   function Generated_Tar_Gzip return Zlib.Byte_Array is
      Status : Zlib.Status_Code;
      Tar    : constant Zlib.Byte_Array := Generated_Tar;
      Result : constant Zlib.Byte_Array := Zlib.GZip (Tar, Zlib.Fixed, Status);
   begin
      if Status /= Zlib.Ok then
         Fail ("generated tar.gz fixture failed");
      end if;
      return Result;
   end Generated_Tar_Gzip;

   function Generated_Zip
     (Method    : Natural := 0;
      Bad_CRC   : Boolean := False;
      Encrypted : Boolean := False)
      return Zlib.Byte_Array
   is
      Name  : constant String := "a.txt";
      Plain : constant Zlib.Byte_Array := Payload_ABC;
      Status : Zlib.Status_Code;
      Payload : constant Zlib.Byte_Array :=
        (if Method = 8 then Zlib.Deflate_Raw (Plain, Zlib.Fixed, Status) else Plain);
      Local_Offset : constant Natural := 0;
      Central_Offset : constant Natural := 30 + Name'Length + Payload'Length;
      Central_Size : constant Natural := 46 + Name'Length;
      EOCD_Offset : constant Natural := Central_Offset + Central_Size;
      Total : constant Natural := EOCD_Offset + 22;
      Bytes : Zlib.Byte_Array (1 .. Total) := [others => 0];
      CRC : constant Natural := (if Bad_CRC then 0 else 16#3524_41C2#);
      Flags : constant Natural := (if Encrypted then 1 else 0);
   begin
      if Method = 8 and then Status /= Zlib.Ok then
         Fail ("generated zip deflate fixture failed");
      end if;
      Put32 (Bytes, Local_Offset, 16#0403_4B50#);
      Put16 (Bytes, Local_Offset + 6, Flags);
      Put16 (Bytes, Local_Offset + 8, Method);
      Put32 (Bytes, Local_Offset + 14, CRC);
      Put32 (Bytes, Local_Offset + 18, Payload'Length);
      Put32 (Bytes, Local_Offset + 22, Plain'Length);
      Put16 (Bytes, Local_Offset + 26, Name'Length);
      Put_Text (Bytes, Local_Offset + 30, Name);
      for Index in Payload'Range loop
         Bytes (Bytes'First + Local_Offset + 30 + Name'Length + Index - Payload'First) :=
           Payload (Index);
      end loop;

      Put32 (Bytes, Central_Offset, 16#0201_4B50#);
      Put16 (Bytes, Central_Offset + 8, Flags);
      Put16 (Bytes, Central_Offset + 10, Method);
      Put32 (Bytes, Central_Offset + 16, CRC);
      Put32 (Bytes, Central_Offset + 20, Payload'Length);
      Put32 (Bytes, Central_Offset + 24, Plain'Length);
      Put16 (Bytes, Central_Offset + 28, Name'Length);
      Put32 (Bytes, Central_Offset + 42, Local_Offset);
      Put_Text (Bytes, Central_Offset + 46, Name);

      Put32 (Bytes, EOCD_Offset, 16#0605_4B50#);
      Put16 (Bytes, EOCD_Offset + 8, 1);
      Put16 (Bytes, EOCD_Offset + 10, 1);
      Put32 (Bytes, EOCD_Offset + 12, Central_Size);
      Put32 (Bytes, EOCD_Offset + 16, Central_Offset);
      return Bytes;
   end Generated_Zip;

   function Generated_Zip_Local_Size_Mismatch return Zlib.Byte_Array is
      Bytes : Zlib.Byte_Array := Generated_Zip;
   begin
      Put32 (Bytes, 18, 4);
      return Bytes;
   end Generated_Zip_Local_Size_Mismatch;

   function Generated_Zip_Data_Descriptor return Zlib.Byte_Array is
      Name  : constant String := "a.txt";
      Plain : constant Zlib.Byte_Array := Payload_ABC;
      Payload : constant Zlib.Byte_Array := Plain;
      CRC : constant Natural := 16#3524_41C2#;
      Flags : constant Natural := 8;
      Method : constant Natural := 0;
      Local_Offset : constant Natural := 0;
      Descriptor_Offset : constant Natural := 30 + Name'Length + Payload'Length;
      Central_Offset : constant Natural := Descriptor_Offset + 16;
      Central_Size : constant Natural := 46 + Name'Length;
      EOCD_Offset : constant Natural := Central_Offset + Central_Size;
      Total : constant Natural := EOCD_Offset + 22;
      Bytes : Zlib.Byte_Array (1 .. Total) := [others => 0];
   begin
      Put32 (Bytes, Local_Offset, 16#0403_4B50#);
      Put16 (Bytes, Local_Offset + 6, Flags);
      Put16 (Bytes, Local_Offset + 8, Method);
      Put16 (Bytes, Local_Offset + 26, Name'Length);
      Put_Text (Bytes, Local_Offset + 30, Name);
      for Index in Payload'Range loop
         Bytes (Bytes'First + Local_Offset + 30 + Name'Length + Index - Payload'First) :=
           Payload (Index);
      end loop;

      Put32 (Bytes, Descriptor_Offset, 16#0807_4B50#);
      Put32 (Bytes, Descriptor_Offset + 4, CRC);
      Put32 (Bytes, Descriptor_Offset + 8, Payload'Length);
      Put32 (Bytes, Descriptor_Offset + 12, Plain'Length);

      Put32 (Bytes, Central_Offset, 16#0201_4B50#);
      Put16 (Bytes, Central_Offset + 8, Flags);
      Put16 (Bytes, Central_Offset + 10, Method);
      Put32 (Bytes, Central_Offset + 16, CRC);
      Put32 (Bytes, Central_Offset + 20, Payload'Length);
      Put32 (Bytes, Central_Offset + 24, Plain'Length);
      Put16 (Bytes, Central_Offset + 28, Name'Length);
      Put32 (Bytes, Central_Offset + 42, Local_Offset);
      Put_Text (Bytes, Central_Offset + 46, Name);

      Put32 (Bytes, EOCD_Offset, 16#0605_4B50#);
      Put16 (Bytes, EOCD_Offset + 8, 1);
      Put16 (Bytes, EOCD_Offset + 10, 1);
      Put32 (Bytes, EOCD_Offset + 12, Central_Size);
      Put32 (Bytes, EOCD_Offset + 16, Central_Offset);
      return Bytes;
   end Generated_Zip_Data_Descriptor;

   function Generated_Zip_ZIP64 return Zlib.Byte_Array is
      Name  : constant String := "a.txt";
      Plain : constant Zlib.Byte_Array := Payload_ABC;
      Payload : constant Zlib.Byte_Array := Plain;
      CRC : constant Natural := 16#3524_41C2#;
      Extra_Len : constant Natural := 20;
      Local_Offset : constant Natural := 0;
      Central_Offset : constant Natural := 30 + Name'Length + Extra_Len + Payload'Length;
      Central_Size : constant Natural := 46 + Name'Length + Extra_Len;
      EOCD_Offset : constant Natural := Central_Offset + Central_Size;
      Total : constant Natural := EOCD_Offset + 22;
      Bytes : Zlib.Byte_Array (1 .. Total) := [others => 0];
   begin
      Put32 (Bytes, Local_Offset, 16#0403_4B50#);
      Put32 (Bytes, Local_Offset + 14, CRC);
      Put32_U (Bytes, Local_Offset + 18, 16#FFFF_FFFF#);
      Put32_U (Bytes, Local_Offset + 22, 16#FFFF_FFFF#);
      Put16 (Bytes, Local_Offset + 26, Name'Length);
      Put16 (Bytes, Local_Offset + 28, Extra_Len);
      Put_Text (Bytes, Local_Offset + 30, Name);
      Put16 (Bytes, Local_Offset + 30 + Name'Length, 16#0001#);
      Put16 (Bytes, Local_Offset + 32 + Name'Length, 16);
      Put64_U (Bytes, Local_Offset + 34 + Name'Length, Interfaces.Unsigned_64 (Plain'Length));
      Put64_U (Bytes, Local_Offset + 42 + Name'Length, Interfaces.Unsigned_64 (Payload'Length));
      for Index in Payload'Range loop
         Bytes (Bytes'First + Local_Offset + 30 + Name'Length + Extra_Len + Index - Payload'First) :=
           Payload (Index);
      end loop;

      Put32 (Bytes, Central_Offset, 16#0201_4B50#);
      Put32 (Bytes, Central_Offset + 16, CRC);
      Put32_U (Bytes, Central_Offset + 20, 16#FFFF_FFFF#);
      Put32_U (Bytes, Central_Offset + 24, 16#FFFF_FFFF#);
      Put16 (Bytes, Central_Offset + 28, Name'Length);
      Put16 (Bytes, Central_Offset + 30, Extra_Len);
      Put32 (Bytes, Central_Offset + 42, Local_Offset);
      Put_Text (Bytes, Central_Offset + 46, Name);
      Put16 (Bytes, Central_Offset + 46 + Name'Length, 16#0001#);
      Put16 (Bytes, Central_Offset + 48 + Name'Length, 16);
      Put64_U (Bytes, Central_Offset + 50 + Name'Length, Interfaces.Unsigned_64 (Plain'Length));
      Put64_U (Bytes, Central_Offset + 58 + Name'Length, Interfaces.Unsigned_64 (Payload'Length));

      Put32 (Bytes, EOCD_Offset, 16#0605_4B50#);
      Put16 (Bytes, EOCD_Offset + 8, 1);
      Put16 (Bytes, EOCD_Offset + 10, 1);
      Put32 (Bytes, EOCD_Offset + 12, Central_Size);
      Put32 (Bytes, EOCD_Offset + 16, Central_Offset);
      return Bytes;
   end Generated_Zip_ZIP64;

   function Generated_Zip_ZIP64_Missing_Extra return Zlib.Byte_Array is
      Bytes : Zlib.Byte_Array := Generated_Zip;
      Central_Offset : constant Natural := 30 + 5 + 3;
   begin
      Put32_U (Bytes, Central_Offset + 20, 16#FFFF_FFFF#);
      Put32_U (Bytes, Central_Offset + 24, 16#FFFF_FFFF#);
      return Bytes;
   end Generated_Zip_ZIP64_Missing_Extra;

   function Generated_Zip_Central_CRC_Mismatch return Zlib.Byte_Array is
      Bytes : Zlib.Byte_Array := Generated_Zip;
      Central_Offset : constant Natural := 30 + 5 + 3;
   begin
      Put32 (Bytes, Central_Offset + 16, 0);
      return Bytes;
   end Generated_Zip_Central_CRC_Mismatch;

   function Generated_Zip_Unicode_Path
     (Bad_CRC     : Boolean := False;
      Bad_Version : Boolean := False)
      return Zlib.Byte_Array
   is
      Name  : constant String := "a.txt";
      Unicode_Name : constant String := "unicode.txt";
      Plain : constant Zlib.Byte_Array := Payload_ABC;
      Payload : constant Zlib.Byte_Array := Plain;
      CRC : constant Natural := 16#3524_41C2#;
      Extra_Len : constant Natural := 4 + 5 + Unicode_Name'Length;
      Local_Offset : constant Natural := 0;
      Central_Offset : constant Natural := 30 + Name'Length + Payload'Length;
      Central_Size : constant Natural := 46 + Name'Length + Extra_Len;
      EOCD_Offset : constant Natural := Central_Offset + Central_Size;
      Total : constant Natural := EOCD_Offset + 22;
      Bytes : Zlib.Byte_Array (1 .. Total) := [others => 0];
      Extra_Offset : constant Natural := Central_Offset + 46 + Name'Length;
   begin
      Put32 (Bytes, Local_Offset, 16#0403_4B50#);
      Put32 (Bytes, Local_Offset + 14, CRC);
      Put32 (Bytes, Local_Offset + 18, Payload'Length);
      Put32 (Bytes, Local_Offset + 22, Plain'Length);
      Put16 (Bytes, Local_Offset + 26, Name'Length);
      Put_Text (Bytes, Local_Offset + 30, Name);
      for Index in Payload'Range loop
         Bytes (Bytes'First + Local_Offset + 30 + Name'Length + Index - Payload'First) :=
           Payload (Index);
      end loop;

      Put32 (Bytes, Central_Offset, 16#0201_4B50#);
      Put32 (Bytes, Central_Offset + 16, CRC);
      Put32 (Bytes, Central_Offset + 20, Payload'Length);
      Put32 (Bytes, Central_Offset + 24, Plain'Length);
      Put16 (Bytes, Central_Offset + 28, Name'Length);
      Put16 (Bytes, Central_Offset + 30, Extra_Len);
      Put32 (Bytes, Central_Offset + 42, Local_Offset);
      Put_Text (Bytes, Central_Offset + 46, Name);
      Put16 (Bytes, Extra_Offset, 16#7075#);
      Put16 (Bytes, Extra_Offset + 2, 5 + Unicode_Name'Length);
      Bytes (Bytes'First + Extra_Offset + 4) :=
        (if Bad_Version then 2 else 1);
      Put32_U
        (Bytes,
         Extra_Offset + 5,
         (if Bad_CRC then 0 else CRC32_String (Name)));
      Put_Text (Bytes, Extra_Offset + 9, Unicode_Name);

      Put32 (Bytes, EOCD_Offset, 16#0605_4B50#);
      Put16 (Bytes, EOCD_Offset + 8, 1);
      Put16 (Bytes, EOCD_Offset + 10, 1);
      Put32 (Bytes, EOCD_Offset + 12, Central_Size);
      Put32 (Bytes, EOCD_Offset + 16, Central_Offset);
      return Bytes;
   end Generated_Zip_Unicode_Path;

   function Generated_Zip_ZIP64_Too_Large return Zlib.Byte_Array is
      Bytes : Zlib.Byte_Array := Generated_Zip_ZIP64;
      Name_Length : constant Natural := 5;
      Central_Offset : constant Natural := 30 + Name_Length + 20 + 3;
      Too_Large : constant Interfaces.Unsigned_64 :=
        Interfaces.Shift_Left (Interfaces.Unsigned_64 (1), 63);
   begin
      Put64_U (Bytes, 30 + Name_Length + 4, Too_Large);
      Put64_U (Bytes, Central_Offset + 46 + Name_Length + 4, Too_Large);
      return Bytes;
   end Generated_Zip_ZIP64_Too_Large;

   function Generated_Zip_Bad_Local_Signature return Zlib.Byte_Array is
      Bytes : Zlib.Byte_Array := Generated_Zip;
   begin
      Put32 (Bytes, 0, 16#0403_4B51#);
      return Bytes;
   end Generated_Zip_Bad_Local_Signature;

   function Generated_Zip_Multi_Disk return Zlib.Byte_Array is
      Bytes       : Zlib.Byte_Array := Generated_Zip;
      EOCD_Offset : constant Natural := Bytes'Length - 22;
   begin
      Put16 (Bytes, EOCD_Offset + 4, 1);
      Put16 (Bytes, EOCD_Offset + 6, 1);
      return Bytes;
   end Generated_Zip_Multi_Disk;

   function Truncated
     (Bytes        : Zlib.Byte_Array;
      Remove_Count : Natural)
      return Zlib.Byte_Array
   is
      New_Length : constant Natural :=
        (if Bytes'Length > Remove_Count then Bytes'Length - Remove_Count else 0);
      Result     : Zlib.Byte_Array (1 .. New_Length);
   begin
      for Index in Result'Range loop
         Result (Index) := Bytes (Bytes'First + Index - Result'First);
      end loop;
      return Result;
   end Truncated;

   function Generated_Fixture (Id : String) return Zlib.Byte_Array is
   begin
      if Id = "tar-basic" then
         return Generated_Tar;
      elsif Id = "tar-gzip-basic" then
         return Generated_Tar_Gzip;
      elsif Id = "tar-duplicate-path" then
         return Generated_Tar_Duplicate_Path;
      elsif Id = "cab-unsupported-method" then
         return Generated_Cab (2);
      elsif Id = "ar-basic" then
         return Generated_Ar;
      elsif Id = "cpio-basic" then
         return Generated_Cpio;
      elsif Id = "iso-basic" then
         return Generated_Iso;
      elsif Id = "cab-stored-basic" then
         return Generated_Cab (0);
      elsif Id = "cab-mszip-basic" then
         return Generated_Cab_MSZIP;
      elsif Id = "xz-unsupported-check" then
         return Generated_Xz_Unsupported_Check;
      elsif Id = "xz-basic" then
         return Generated_Xz;
      elsif Id = "seven-zip-basic" then
         return Generated_Seven_Zip;
      elsif Id = "seven-zip-encrypted" then
         return Generated_Seven_Zip_Encrypted;
      elsif Id = "rar-unsupported" then
         return Generated_Rar_Unsupported;
      elsif Id = "rar-stored-basic" then
         return Generated_Rar_Stored;
      elsif Id = "rar-compressed-method" then
         return Generated_Rar_Compressed_Method;
      elsif Id = "rar-encrypted" then
         return Generated_Rar_Encrypted;
      elsif Id = "rar5-unsupported" then
         return Generated_Rar5_Unsupported;
      elsif Id = "split-zip-unsupported" then
         return Generated_Split_Zip_Unsupported;
      elsif Id = "bzip2-basic" then
         return Generated_BZip2;
      elsif Id = "zstd-basic" then
         return Generated_Zstd;
      elsif Id = "zip-stored-basic" then
         return Generated_Zip;
      elsif Id = "zip-deflate-basic" then
         return Generated_Zip (Method => 8);
      elsif Id = "zip-data-descriptor" then
         return Generated_Zip_Data_Descriptor;
      elsif Id = "zip-zip64-basic" then
         return Generated_Zip_ZIP64;
      elsif Id = "zip-unicode-path" then
         return Generated_Zip_Unicode_Path;
      elsif Id = "gzip-basic" then
         return Generated_Gzip;
      elsif Id = "gzip-empty" then
         return Generated_Gzip_Empty;
      elsif Id = "zip-bad-crc" then
         return Generated_Zip (Bad_CRC => True);
      elsif Id = "zip-central-crc-mismatch" then
         return Generated_Zip_Central_CRC_Mismatch;
      elsif Id = "zip-unicode-path-bad-crc" then
         return Generated_Zip_Unicode_Path (Bad_CRC => True);
      elsif Id = "zip-unicode-path-bad-version" then
         return Generated_Zip_Unicode_Path (Bad_Version => True);
      elsif Id = "zip-unsupported-method" then
         return Generated_Zip (Method => 97);
      elsif Id = "zip-ppmd" then
         return Generated_Zip (Method => 98);
      elsif Id = "zip-encrypted" then
         return Generated_Zip (Encrypted => True);
      elsif Id = "zip-zip64-missing-extra" then
         return Generated_Zip_ZIP64_Missing_Extra;
      elsif Id = "zip-zip64-too-large" then
         return Generated_Zip_ZIP64_Too_Large;
      elsif Id = "zip-local-size-mismatch" then
         return Generated_Zip_Local_Size_Mismatch;
      elsif Id = "zip-bad-local-signature" then
         return Generated_Zip_Bad_Local_Signature;
      elsif Id = "zip-multi-disk" then
         return Generated_Zip_Multi_Disk;
      elsif Id = "gzip-bad-header-crc" then
         return Generated_Gzip_Bad_Header_CRC;
      elsif Id = "gzip-bad-trailer" then
         return Generated_Gzip_Bad_Trailer;
      elsif Id = "zip-truncated-central" then
         return Truncated (Generated_Zip, 12);
      elsif Id = "gzip-truncated" then
         return Truncated (Generated_Gzip, 3);
      elsif Id = "tar-truncated" then
         return Truncated (Generated_Tar, 1_400);
      else
         Fail ("unknown generated fixture id: " & Id);
         return [];
      end if;
   end Generated_Fixture;

   function Archive_Input (Value : String) return Zlib.Byte_Array is
   begin
      if Value = "zip-central-crc-mismatch" then
         return Generated_Fixture ("zip-central-crc-mismatch");
      elsif Value = "zip-zip64-missing-extra" then
         return Generated_Fixture ("zip-zip64-missing-extra");
      elsif Value = "zip-unsupported-method" then
         return Generated_Fixture ("zip-unsupported-method");
      elsif Value = "zip-encrypted" then
         return Generated_Fixture ("zip-encrypted");
      elsif Value = "zip-local-size-mismatch" then
         return Generated_Fixture ("zip-local-size-mismatch");
      elsif Value = "zip-bad-local-signature" then
         return Generated_Fixture ("zip-bad-local-signature");
      elsif Value = "gzip-bad-header-crc" then
         return Generated_Fixture ("gzip-bad-header-crc");
      elsif Value = "gzip-bad-trailer" then
         return Generated_Fixture ("gzip-bad-trailer");
      else
         return Generated_Fixture (Value);
      end if;
   end Archive_Input;

   procedure Validate_Generated_Fixture
     (Id     : String;
      Format : String;
      Bytes  : Zlib.Byte_Array)
   is
      Source_Name : constant String :=
        (if Format = "tar" then "fixture.tar"
         elsif Format = "tar.gz" then "fixture.tar.gz"
         elsif Format = "zip" then "fixture.zip"
         elsif Format = "gzip" then "fixture.gz"
         else "fixture.bin");
      Opened : constant Archive.Archives.Readers.Dispatch.Open_Result :=
        Open_Dispatch (Bytes, Source_Name);
   begin
      if Id = "zip-bad-crc" then
         if Opened.Status /= Archive.Archives.Errors.Ok then
            Fail ("generated bad-CRC ZIP should remain indexable");
         end if;
      elsif Id = "zip-central-crc-mismatch" then
         if Opened.Status /= Archive.Archives.Errors.Ok then
            Fail ("generated central/local CRC mismatch ZIP should remain indexable");
         end if;
      elsif Id = "zip-unicode-path-bad-crc"
        or else Id = "zip-unicode-path-bad-version"
        or else Id = "zip-zip64-missing-extra"
        or else Id = "zip-zip64-too-large"
        or else Id = "zip-local-size-mismatch"
        or else Id = "zip-bad-local-signature"
        or else Id = "gzip-bad-header-crc"
        or else Id = "zip-truncated-central"
        or else Id = "tar-truncated"
      then
         if Opened.Status /= Archive.Archives.Errors.Invalid_Format then
            Fail ("generated malformed fixture " & Id & " should be rejected as invalid");
         end if;
      elsif Id = "gzip-truncated" then
         if Opened.Status /= Archive.Archives.Errors.Ok then
            Fail ("generated truncated gzip should publish bounded metadata");
         end if;
      elsif Id = "cab-unsupported-method" then
         if Opened.Status /= Archive.Archives.Errors.Unsupported_Method then
            Fail ("generated unsupported CAB method should be rejected as unsupported");
         end if;
      elsif Id = "xz-unsupported-check" then
         if Opened.Status /= Archive.Archives.Errors.Unsupported_Method then
            Fail ("generated unsupported XZ check should be rejected as unsupported");
         end if;
      elsif Id = "rar-unsupported" then
         if Opened.Status /= Archive.Archives.Errors.Invalid_Format then
            Fail ("generated malformed RAR should be rejected as invalid");
         end if;
      elsif Id = "rar-stored-basic" then
         if Opened.Status /= Archive.Archives.Errors.Ok then
            Fail ("generated RAR4 stored fixture should be supported");
         end if;
      elsif Id = "rar-compressed-method"
        or else Id = "rar-encrypted"
      then
         if Opened.Status /= Archive.Archives.Errors.Ok then
            Fail ("generated RAR4 unsupported-subtype fixture should remain indexable");
         end if;
      elsif Id = "rar5-unsupported" then
         --  zlib reads RAR5; this one's header has a wrong checksum.
         if Opened.Status /= Archive.Archives.Errors.Invalid_Format then
            Fail ("generated RAR5 with a damaged header should be rejected as invalid");
         end if;
      elsif Id = "split-zip-unsupported" then
         if Opened.Status /= Archive.Archives.Errors.Unsupported_Format then
            Fail ("generated split ZIP should be rejected as unsupported");
         end if;
      elsif Id = "zip-multi-disk" then
         if Opened.Status /= Archive.Archives.Errors.Unsupported_Format then
            Fail ("generated multi-disk ZIP should be rejected as unsupported");
         end if;
      elsif Opened.Status /= Archive.Archives.Errors.Ok then
         Fail ("generated fixture " & Id & " does not reopen through dispatch");
      elsif Archive.Archives.Index.Physical_Count (Opened.Index) = 0 then
         Fail ("generated fixture " & Id & " has no physical entries");
      end if;
   end Validate_Generated_Fixture;

   procedure Check_Fixture_Line (Line : String; Line_Number : Positive) is
      Id       : constant String := Field_Value (Line, "id");
      Path     : constant String := Field_Value (Line, "path");
      Format   : constant String := Field_Value (Line, "format");
      Purpose  : constant String := Field_Value (Line, "purpose");
      Size_Text : constant String := Field_Value (Line, "size");
      CRC_Text : constant String := Ada.Characters.Handling.To_Upper
        (Field_Value (Line, "crc32"));
      Generated : constant Boolean := Has_Prefix (Path, "generated:");
      Full     : constant String := Root & "/" & Path;
      Expected_Size : Natural;
   begin
      if Id = "" or else Path = "" or else Format = ""
        or else Purpose = "" or else Size_Text = "" or else CRC_Text = ""
      then
         Fail
           (Root & "/tests/fixtures/manifest.txt:"
            & Line_Number'Image & ": fixture entry has missing fields");
      end if;

      if not Generated and then not Has_Prefix (Path, "tests/fixtures/") then
         Fail
           (Root & "/tests/fixtures/manifest.txt:"
            & Line_Number'Image & ": fixture path must stay under tests/fixtures");
      end if;

      if Generated and then Path /= "generated:" & Id then
         Fail
           (Root & "/tests/fixtures/manifest.txt:"
            & Line_Number'Image & ": generated fixture path must match id");
      end if;

      if not Generated and then not Ada.Directories.Exists (Full) then
         Fail (Full & ": listed fixture is missing");
      end if;

      Expected_Size := Natural'Value (Size_Text);
      if Generated then
         declare
            Bytes      : constant Zlib.Byte_Array := Generated_Fixture (Id);
            Actual_CRC : constant String := To_Hex8 (CRC32_Compute (Bytes));
         begin
            if Bytes'Length /= Expected_Size then
               Fail
                 (Full & ": fixture size mismatch, expected "
                  & Size_Text & " got" & Bytes'Length'Image);
            end if;

            if CRC_Text'Length /= 8 or else Actual_CRC /= CRC_Text then
               Fail
                 (Full & ": fixture CRC32 mismatch, expected "
                  & CRC_Text & " got " & Actual_CRC);
            end if;

            Validate_Generated_Fixture (Id, Format, Bytes);
         end;
      else
         declare
            Hashed     : constant File_CRC_Result := Compute_File_CRC32 (Full);
            Actual_CRC : constant String := To_Hex8 (Hashed.CRC);
         begin
            if Hashed.Bytes /= Expected_Size then
               Fail
                 (Full & ": fixture size mismatch, expected "
                  & Size_Text & " got" & Hashed.Bytes'Image);
            end if;

            if CRC_Text'Length /= 8 or else Actual_CRC /= CRC_Text then
               Fail
                 (Full & ": fixture CRC32 mismatch, expected "
                  & CRC_Text & " got " & Actual_CRC);
            end if;
         end;
      end if;
   exception
      when Constraint_Error =>
         Fail
           (Root & "/tests/fixtures/manifest.txt:"
            & Line_Number'Image & ": invalid numeric fixture field");
   end Check_Fixture_Line;

   procedure Check_Fixtures is
      Manifest : constant String := Root & "/tests/fixtures/manifest.txt";
      File     : Ada.Text_IO.File_Type;
      Buffer   : String (1 .. 1024);
      Last     : Natural;
      Line_No  : Natural := 0;
      Count    : Natural := 0;
      Has_Tar   : Boolean := False;
      Has_Settings_Current : Boolean := False;
      Has_Settings_Migration : Boolean := False;
      Has_Settings_Invalid : Boolean := False;
      Has_Tar_Gzip : Boolean := False;
      Has_Zip_Stored : Boolean := False;
      Has_Zip_Deflate : Boolean := False;
      Has_Zip_Descriptor : Boolean := False;
      Has_Zip64 : Boolean := False;
      Has_Gzip : Boolean := False;
      Has_Gzip_Empty : Boolean := False;
      Has_Tar_Duplicate : Boolean := False;
      Has_Ar : Boolean := False;
      Has_Cpio : Boolean := False;
      Has_Iso : Boolean := False;
      Has_Cab_Stored : Boolean := False;
      Has_Cab_MSZIP : Boolean := False;
      Has_Cab_Unsupported : Boolean := False;
      Has_Xz_Unsupported : Boolean := False;
      Has_Xz : Boolean := False;
      Has_Seven_Zip : Boolean := False;
      Has_Seven_Zip_Encrypted : Boolean := False;
      Has_Rar_Stored : Boolean := False;
      Has_Rar_Compressed : Boolean := False;
      Has_Rar_Encrypted : Boolean := False;
      Has_Rar5_Unsupported : Boolean := False;
      Has_Split_Zip_Unsupported : Boolean := False;
      Has_BZip2 : Boolean := False;
      Has_Zstd : Boolean := False;
      Has_Zip_Bad_CRC : Boolean := False;
      Has_Zip_Central_CRC_Mismatch : Boolean := False;
      Has_Zip_Unicode_Bad_CRC : Boolean := False;
      Has_Zip_Unicode_Bad_Version : Boolean := False;
      Has_Zip_Unsupported : Boolean := False;
      Has_Zip_PPMd : Boolean := False;
      Has_Zip_Encrypted : Boolean := False;
      Has_Zip64_Missing_Extra : Boolean := False;
      Has_Zip64_Too_Large : Boolean := False;
      Has_Zip_Local_Size_Mismatch : Boolean := False;
      Has_Zip_Bad_Local_Signature : Boolean := False;
      Has_Zip_Multi_Disk : Boolean := False;
      Has_Gzip_Bad_Header_CRC : Boolean := False;
      Has_Gzip_Bad_Trailer : Boolean := False;
   begin
      if not Ada.Directories.Exists (Manifest) then
         Fail (Manifest & ": fixture manifest is missing");
      end if;

      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Manifest);
      while not Ada.Text_IO.End_Of_File (File) loop
         Ada.Text_IO.Get_Line (File, Buffer, Last);
         Line_No := Line_No + 1;

         declare
            Line : constant String := Buffer (1 .. Last);
         begin
            if Last = 0 or else Line (Line'First) = '#' then
               null;
            elsif Has_Prefix (Line, "fixture ") then
               Check_Fixture_Line (Line, Positive (Line_No));
               declare
                  Id : constant String := Field_Value (Line, "id");
               begin
                  if Id = "tar-basic" then
                     Has_Tar := True;
                  elsif Id = "settings-current-valid" then
                     Has_Settings_Current := True;
                  elsif Id = "settings-schema0-migration" then
                     Has_Settings_Migration := True;
                  elsif Id = "settings-invalid-future-schema" then
                     Has_Settings_Invalid := True;
                  elsif Id = "tar-gzip-basic" then
                     Has_Tar_Gzip := True;
                  elsif Id = "tar-duplicate-path" then
                     Has_Tar_Duplicate := True;
                  elsif Id = "ar-basic" then
                     Has_Ar := True;
                  elsif Id = "cpio-basic" then
                     Has_Cpio := True;
                  elsif Id = "iso-basic" then
                     Has_Iso := True;
                  elsif Id = "cab-stored-basic" then
                     Has_Cab_Stored := True;
                  elsif Id = "cab-mszip-basic" then
                     Has_Cab_MSZIP := True;
                  elsif Id = "cab-unsupported-method" then
                     Has_Cab_Unsupported := True;
                  elsif Id = "xz-unsupported-check" then
                     Has_Xz_Unsupported := True;
                  elsif Id = "xz-basic" then
                     Has_Xz := True;
                  elsif Id = "seven-zip-basic" then
                     Has_Seven_Zip := True;
                  elsif Id = "seven-zip-encrypted" then
                     Has_Seven_Zip_Encrypted := True;
                  elsif Id = "rar-stored-basic" then
                     Has_Rar_Stored := True;
                  elsif Id = "rar-compressed-method" then
                     Has_Rar_Compressed := True;
                  elsif Id = "rar-encrypted" then
                     Has_Rar_Encrypted := True;
                  elsif Id = "rar5-unsupported" then
                     Has_Rar5_Unsupported := True;
                  elsif Id = "split-zip-unsupported" then
                     Has_Split_Zip_Unsupported := True;
                  elsif Id = "bzip2-basic" then
                     Has_BZip2 := True;
                  elsif Id = "zstd-basic" then
                     Has_Zstd := True;
                  elsif Id = "zip-stored-basic" then
                     Has_Zip_Stored := True;
                  elsif Id = "zip-deflate-basic" then
                     Has_Zip_Deflate := True;
                  elsif Id = "zip-data-descriptor" then
                     Has_Zip_Descriptor := True;
                  elsif Id = "zip-zip64-basic" then
                     Has_Zip64 := True;
                  elsif Id = "gzip-basic" then
                     Has_Gzip := True;
                  elsif Id = "gzip-empty" then
                     Has_Gzip_Empty := True;
                  elsif Id = "zip-bad-crc" then
                     Has_Zip_Bad_CRC := True;
                  elsif Id = "zip-central-crc-mismatch" then
                     Has_Zip_Central_CRC_Mismatch := True;
                  elsif Id = "zip-unicode-path-bad-crc" then
                     Has_Zip_Unicode_Bad_CRC := True;
                  elsif Id = "zip-unicode-path-bad-version" then
                     Has_Zip_Unicode_Bad_Version := True;
                  elsif Id = "zip-unsupported-method" then
                     Has_Zip_Unsupported := True;
                  elsif Id = "zip-ppmd" then
                     Has_Zip_PPMd := True;
                  elsif Id = "zip-encrypted" then
                     Has_Zip_Encrypted := True;
                  elsif Id = "zip-zip64-missing-extra" then
                     Has_Zip64_Missing_Extra := True;
                  elsif Id = "zip-zip64-too-large" then
                     Has_Zip64_Too_Large := True;
                  elsif Id = "zip-local-size-mismatch" then
                     Has_Zip_Local_Size_Mismatch := True;
                  elsif Id = "zip-bad-local-signature" then
                     Has_Zip_Bad_Local_Signature := True;
                  elsif Id = "zip-multi-disk" then
                     Has_Zip_Multi_Disk := True;
                  elsif Id = "gzip-bad-header-crc" then
                     Has_Gzip_Bad_Header_CRC := True;
                  elsif Id = "gzip-bad-trailer" then
                     Has_Gzip_Bad_Trailer := True;
                  end if;
               end;
               Count := Count + 1;
            else
               Fail (Manifest & ":" & Line_No'Image & ": unknown manifest record");
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (File);

      if Count = 0 then
         Fail (Manifest & ": fixture manifest contains no fixtures");
      elsif not Has_Settings_Current or else not Has_Settings_Migration
        or else not Has_Settings_Invalid
        or else not Has_Tar or else not Has_Tar_Gzip or else not Has_Zip_Stored
        or else not Has_Zip_Deflate or else not Has_Gzip
        or else not Has_Tar_Duplicate
        or else not Has_Ar
        or else not Has_Cpio
        or else not Has_Iso
        or else not Has_Cab_Stored
        or else not Has_Cab_MSZIP
        or else not Has_Cab_Unsupported
        or else not Has_Xz_Unsupported
        or else not Has_Xz
        or else not Has_Seven_Zip
        or else not Has_Seven_Zip_Encrypted
        or else not Has_Rar_Stored
        or else not Has_Rar_Compressed
        or else not Has_Rar_Encrypted
        or else not Has_Rar5_Unsupported
        or else not Has_Split_Zip_Unsupported
        or else not Has_BZip2
        or else not Has_Zstd
        or else not Has_Zip_Descriptor or else not Has_Zip64
        or else not Has_Gzip_Empty
        or else not Has_Zip_Bad_CRC
        or else not Has_Zip_Central_CRC_Mismatch
        or else not Has_Zip_Unicode_Bad_CRC
        or else not Has_Zip_Unicode_Bad_Version
        or else not Has_Zip_Unsupported or else not Has_Zip_PPMd
        or else not Has_Zip_Encrypted
        or else not Has_Zip64_Missing_Extra
        or else not Has_Zip64_Too_Large
        or else not Has_Zip_Local_Size_Mismatch
        or else not Has_Zip_Bad_Local_Signature
        or else not Has_Zip_Multi_Disk
        or else not Has_Gzip_Bad_Header_CRC
        or else not Has_Gzip_Bad_Trailer
      then
         Fail (Manifest & ": fixture manifest is missing required archive matrix entries");
      end if;
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         raise;
   end Check_Fixtures;

   procedure Require_Manifest_Text
     (Relative_Path : String;
      Marker        : String)
   is
      Path    : constant String := Root & "/" & Relative_Path;
      Content : constant String := To_String (Read_Text_File (Path));
   begin
      if not Contains (Content, Marker) then
         Fail (Path & ": missing dependency/license marker: " & Marker);
      end if;
   end Require_Manifest_Text;

   procedure Check_Dependency_Licenses is
   begin
      Require_Manifest_Text ("alire.toml", "licenses = ""MIT OR Apache-2.0 WITH LLVM-exception""");
      Require_Manifest_Text ("tests/alire.toml", "licenses = ""MIT OR Apache-2.0 WITH LLVM-exception""");
      Require_Manifest_Text ("alire.toml", "guikit = ""*""");
      Require_Manifest_Text ("alire.toml", "i18n = ""*""");
      Require_Manifest_Text ("alire.toml", "messages = ""*""");
      Require_Manifest_Text ("alire.toml", "tarlib = ""*""");
      Require_Manifest_Text ("alire.toml", "zlib = ""*""");
      Require_Manifest_Text ("alire.toml", "cryptolib = ""*""");
      Require_Manifest_Text ("alire.toml", "hostkit = ""*""");
      Require_Manifest_Text ("alire.toml", "textrender = ""*""");
      Require_Manifest_Text ("tests/alire.toml", "archive = ""*""");
      Require_Manifest_Text ("tests/alire.toml", "messages = ""*""");
      Require_Manifest_Text ("tests/alire.toml", "project_tools = ""*""");
      Require_Manifest_Text ("tests/alire.toml", "tarlib = ""*""");
      Require_Manifest_Text ("tests/alire.toml", "aunit = ""^26.0.0""");
      Require_Manifest_Text ("tests/alire.toml", "project_tools = { path = ""../../project_tools"" }");
      Require_Manifest_Text ("docs/phase-0-dependency-audit.md", "`project_tools` exposes Ada process");
      Require_Manifest_Text ("docs/release-guide.md", "dependency/license checks are enforced by Ada tooling");
   end Check_Dependency_Licenses;

   function Decode_Token (Value : String) return String is
   begin
      if Value = "__empty__" then
         return "";
      else
         return Value;
      end if;
   end Decode_Token;

   function Parse_Safety (Value : String) return Archive.Archives.Entries.Path_Safety is
   begin
      if Value = "Safe_Path" then
         return Archive.Archives.Entries.Safe_Path;
      elsif Value = "Empty_Path" then
         return Archive.Archives.Entries.Empty_Path;
      elsif Value = "Absolute_Path" then
         return Archive.Archives.Entries.Absolute_Path;
      elsif Value = "Parent_Traversal" then
         return Archive.Archives.Entries.Parent_Traversal;
      elsif Value = "Windows_Drive_Path" then
         return Archive.Archives.Entries.Windows_Drive_Path;
      elsif Value = "Windows_UNC_Path" then
         return Archive.Archives.Entries.Windows_UNC_Path;
      elsif Value = "Alternate_Data_Stream" then
         return Archive.Archives.Entries.Alternate_Data_Stream;
      elsif Value = "Reserved_Name" then
         return Archive.Archives.Entries.Reserved_Name;
      elsif Value = "Invalid_Component" then
         return Archive.Archives.Entries.Invalid_Component;
      elsif Value = "Too_Long" then
         return Archive.Archives.Entries.Too_Long;
      elsif Value = "Unsafe_Encoding" then
         return Archive.Archives.Entries.Unsafe_Encoding;
      else
         Fail ("unknown corpus path-safety value: " & Value);
         return Archive.Archives.Entries.Unsafe_Encoding;
      end if;
   end Parse_Safety;

   function Parse_Decision (Value : String) return Archive.Extraction.Paths.Path_Decision is
   begin
      if Value = "Path_Accepted" then
         return Archive.Extraction.Paths.Path_Accepted;
      elsif Value = "Path_Blocked_Unsafe" then
         return Archive.Extraction.Paths.Path_Blocked_Unsafe;
      elsif Value = "Path_Blocked_Empty" then
         return Archive.Extraction.Paths.Path_Blocked_Empty;
      elsif Value = "Path_Blocked_Unsupported_Entry" then
         return Archive.Extraction.Paths.Path_Blocked_Unsupported_Entry;
      else
         Fail ("unknown corpus path-decision value: " & Value);
         return Archive.Extraction.Paths.Path_Blocked_Unsafe;
      end if;
   end Parse_Decision;

   function Parse_Platform (Value : String) return Archive.Extraction.Paths.Platform_Path_Model is
   begin
      if Value = "POSIX" then
         return Archive.Extraction.Paths.POSIX_Path_Model;
      elsif Value = "Windows" then
         return Archive.Extraction.Paths.Windows_Path_Model;
      elsif Value = "MacOS" then
         return Archive.Extraction.Paths.MacOS_Path_Model;
      else
         Fail ("unknown corpus platform value: " & Value);
         return Archive.Extraction.Paths.POSIX_Path_Model;
      end if;
   end Parse_Platform;

   function Parse_Format (Value : String) return Archive.Archives.Formats.Format_Id is
   begin
      if Value = "Unknown_Format" then
         return Archive.Archives.Formats.Unknown_Format;
      elsif Value = "Seven_Zip_Format" then
         return Archive.Archives.Formats.Seven_Zip_Format;
      elsif Value = "Zstd_Format" then
         return Archive.Archives.Formats.Zstd_Format;
      elsif Value = "Xz_Format" then
         return Archive.Archives.Formats.Xz_Format;
      elsif Value = "BZip2_Format" then
         return Archive.Archives.Formats.BZip2_Format;
      elsif Value = "Rar_Format" then
         return Archive.Archives.Formats.Rar_Format;
      elsif Value = "Zip_Format" then
         return Archive.Archives.Formats.Zip_Format;
      elsif Value = "GZip_Format" then
         return Archive.Archives.Formats.GZip_Format;
      elsif Value = "Tar_Format" then
         return Archive.Archives.Formats.Tar_Format;
      elsif Value = "Cab_Format" then
         return Archive.Archives.Formats.Cab_Format;
      elsif Value = "Cpio_Format" then
         return Archive.Archives.Formats.Cpio_Format;
      elsif Value = "Iso_Format" then
         return Archive.Archives.Formats.Iso_Format;
      elsif Value = "Ar_Format" then
         return Archive.Archives.Formats.Ar_Format;
      elsif Value = "Split_Zip_Format" then
         return Archive.Archives.Formats.Split_Zip_Format;
      else
         Fail ("unknown corpus format value: " & Value);
         return Archive.Archives.Formats.Unknown_Format;
      end if;
   end Parse_Format;

   function Parse_Detection_Status
     (Value : String) return Archive.Archives.Formats.Detection_Status
   is
   begin
      if Value = "Detected" then
         return Archive.Archives.Formats.Detected;
      elsif Value = "Recognized_Unsupported" then
         return Archive.Archives.Formats.Recognized_Unsupported;
      elsif Value = "Invalid" then
         return Archive.Archives.Formats.Invalid;
      else
         Fail ("unknown corpus detection-status value: " & Value);
         return Archive.Archives.Formats.Invalid;
      end if;
   end Parse_Detection_Status;

   function Parse_Error_Code
     (Value : String) return Archive.Archives.Errors.Error_Code
   is
   begin
      if Value = "Ok" then
         return Archive.Archives.Errors.Ok;
      elsif Value = "Read_Failed" then
         return Archive.Archives.Errors.Read_Failed;
      elsif Value = "Write_Failed" then
         return Archive.Archives.Errors.Write_Failed;
      elsif Value = "Invalid_Format" then
         return Archive.Archives.Errors.Invalid_Format;
      elsif Value = "Unsupported_Format" then
         return Archive.Archives.Errors.Unsupported_Format;
      elsif Value = "Unsupported_Method" then
         return Archive.Archives.Errors.Unsupported_Method;
      elsif Value = "Zlib_Failed" then
         return Archive.Archives.Errors.Zlib_Failed;
      elsif Value = "Limit_Exceeded" then
         return Archive.Archives.Errors.Limit_Exceeded;
      elsif Value = "Cancelled" then
         return Archive.Archives.Errors.Cancelled;
      else
         Fail ("unknown corpus archive error value: " & Value);
         return Archive.Archives.Errors.Invalid_Format;
      end if;
   end Parse_Error_Code;

   function Format_Input (Value : String) return Zlib.Byte_Array is
   begin
      if Value = "7z-signature" then
         return [16#37#, 16#7A#, 16#BC#, 16#AF#, 16#27#, 16#1C#];
      elsif Value = "zstd-signature" then
         return [16#28#, 16#B5#, 16#2F#, 16#FD#];
      elsif Value = "xz-signature" then
         return [16#FD#, 16#37#, 16#7A#, 16#58#, 16#5A#, 16#00#];
      elsif Value = "bzip2-signature" then
         return [Character'Pos ('B'), Character'Pos ('Z'), Character'Pos ('h')];
      elsif Value = "rar-signature" or else Value = "rar4-signature" then
         return [16#52#, 16#61#, 16#72#, 16#21#, 16#1A#, 16#07#, 16#00#];
      elsif Value = "rar5-signature" then
         return [16#52#, 16#61#, 16#72#, 16#21#, 16#1A#, 16#07#, 16#01#, 16#00#];
      elsif Value = "rar-bad-version" then
         return [16#52#, 16#61#, 16#72#, 16#21#, 16#1A#, 16#07#, 16#02#, 16#00#];
      elsif Value = "random-bytes" then
         return [16#6E#, 16#6F#, 16#74#, 16#61#, 16#72#, 16#63#];
      elsif Value = "cab-signature" then
         return [Character'Pos ('M'), Character'Pos ('S'), Character'Pos ('C'), Character'Pos ('F')];
      elsif Value = "cpio-newc-signature" then
         return
           [Character'Pos ('0'), Character'Pos ('7'), Character'Pos ('0'),
            Character'Pos ('7'), Character'Pos ('0'), Character'Pos ('1')];
      elsif Value = "ar-signature" then
         return
           [Character'Pos ('!'), Character'Pos ('<'), Character'Pos ('a'),
            Character'Pos ('r'), Character'Pos ('c'), Character'Pos ('h'),
            Character'Pos ('>'), 16#0A#];
      elsif Value = "split-zip-signature" then
         return [16#50#, 16#4B#, 16#07#, 16#08#];
      elsif Value = "iso-signature" then
         declare
            Result : Zlib.Byte_Array (1 .. 32_774) := [others => 0];
         begin
            Result (32_770) := Character'Pos ('C');
            Result (32_771) := Character'Pos ('D');
            Result (32_772) := Character'Pos ('0');
            Result (32_773) := Character'Pos ('0');
            Result (32_774) := Character'Pos ('1');
            return Result;
         end;
      else
         Fail ("unknown corpus format input: " & Value);
         return [];
      end if;
   end Format_Input;

   procedure Check_Path_Corpus_Case
     (Line : String; Line_Number : Positive; Id : String)
   is
      Input    : constant String := Decode_Token (Field_Value (Line, "input"));
      Expected : constant Archive.Archives.Entries.Path_Safety :=
        Parse_Safety (Field_Value (Line, "safety"));
      Expected_Decision : constant Archive.Extraction.Paths.Path_Decision :=
        Parse_Decision (Field_Value (Line, "decision"));
      Platform : constant Archive.Extraction.Paths.Platform_Path_Model :=
        Parse_Platform (Field_Value (Line, "platform"));
      Item     : Archive.Archives.Entries.Archive_Entry;
      Planned  : Archive.Extraction.Paths.Planned_Path;
   begin
      Item.Kind := Archive.Archives.Entries.Regular_File;
      Item.Original_Path := To_Unbounded_String (Input);
      Planned := Archive.Extraction.Paths.Plan_Relative_Path (Item, Platform);

      if Planned.Safety /= Expected then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " safety mismatch");
      elsif Planned.Decision /= Expected_Decision then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " extraction decision mismatch");
      end if;
   end Check_Path_Corpus_Case;

   procedure Check_Platform_Key_Corpus_Case
     (Line : String; Line_Number : Positive; Id : String)
   is
      Input    : constant String := Decode_Token (Field_Value (Line, "input"));
      Expected : constant String := Decode_Token (Field_Value (Line, "expected"));
      Platform : constant Archive.Extraction.Paths.Platform_Path_Model :=
        Parse_Platform (Field_Value (Line, "platform"));
      Item     : Archive.Archives.Entries.Archive_Entry;
      Planned  : Archive.Extraction.Paths.Planned_Path;
   begin
      Item.Kind := Archive.Archives.Entries.Regular_File;
      Item.Original_Path := To_Unbounded_String (Input);
      Planned := Archive.Extraction.Paths.Plan_Relative_Path (Item, Platform);

      if To_String (Planned.Relative_Key) /= Expected then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " platform key mismatch");
      end if;
   end Check_Platform_Key_Corpus_Case;

   procedure Check_Platform_Collision_Corpus_Case
     (Line : String; Line_Number : Positive; Id : String)
   is
      Left_Input  : constant String := Decode_Token (Field_Value (Line, "left"));
      Right_Input : constant String := Decode_Token (Field_Value (Line, "right"));
      Expected_Text : constant String := Field_Value (Line, "collision");
      Platform : constant Archive.Extraction.Paths.Platform_Path_Model :=
        Parse_Platform (Field_Value (Line, "platform"));
      Left_Item  : Archive.Archives.Entries.Archive_Entry;
      Right_Item : Archive.Archives.Entries.Archive_Entry;
      Left_Path  : Archive.Extraction.Paths.Planned_Path;
      Right_Path : Archive.Extraction.Paths.Planned_Path;
      Expected   : Boolean;
   begin
      if Expected_Text = "true" then
         Expected := True;
      elsif Expected_Text = "false" then
         Expected := False;
      else
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " has invalid collision expectation");
      end if;

      Left_Item.Kind := Archive.Archives.Entries.Regular_File;
      Left_Item.Original_Path := To_Unbounded_String (Left_Input);
      Right_Item.Kind := Archive.Archives.Entries.Regular_File;
      Right_Item.Original_Path := To_Unbounded_String (Right_Input);
      Left_Path := Archive.Extraction.Paths.Plan_Relative_Path (Left_Item, Platform);
      Right_Path := Archive.Extraction.Paths.Plan_Relative_Path (Right_Item, Platform);

      if (Left_Path.Decision = Archive.Extraction.Paths.Path_Accepted
          and then Right_Path.Decision = Archive.Extraction.Paths.Path_Accepted
          and then To_String (Left_Path.Relative_Key) =
                   To_String (Right_Path.Relative_Key)) /= Expected
      then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " platform collision mismatch");
      end if;
   end Check_Platform_Collision_Corpus_Case;

   procedure Check_Format_Corpus_Case
     (Line : String; Line_Number : Positive; Id : String)
   is
      Bytes : constant Zlib.Byte_Array := Format_Input (Field_Value (Line, "input"));
      Detection : constant Archive.Archives.Formats.Detection_Result :=
        Detect_Bytes (Bytes);
      Expected_Format : constant Archive.Archives.Formats.Format_Id :=
        Parse_Format (Field_Value (Line, "expected"));
      Expected_Status : constant Archive.Archives.Formats.Detection_Status :=
        Parse_Detection_Status (Field_Value (Line, "status"));
   begin
      if Detection.Format /= Expected_Format then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " format mismatch");
      elsif Detection.Status /= Expected_Status then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " detection status mismatch");
      end if;
   end Check_Format_Corpus_Case;

   procedure Check_Archive_Corpus_Case
     (Line : String; Line_Number : Positive; Id : String)
   is
      Bytes : constant Zlib.Byte_Array := Archive_Input (Field_Value (Line, "input"));
      Source : constant String := Field_Value (Line, "source");
      Expected_Status : constant Archive.Archives.Errors.Error_Code :=
        Parse_Error_Code (Field_Value (Line, "open"));
      Expected_Entries : constant Natural := Natural'Value (Field_Value (Line, "entries"));
      Expected_Payload : constant String := Field_Value (Line, "payload");

      function Ends_With (Value : String; Suffix : String) return Boolean is
      begin
         return Value'Length >= Suffix'Length
           and then Value (Value'Last - Suffix'Length + 1 .. Value'Last) = Suffix;
      end Ends_With;

      function Volume_Suffix (N : Positive) return String is
         Hundreds : constant Natural := (N / 100) mod 10;
         Tens     : constant Natural := (N / 10) mod 10;
         Ones     : constant Natural := N mod 10;
      begin
         return
           Character'Val (Character'Pos ('0') + Hundreds)
           & Character'Val (Character'Pos ('0') + Tens)
           & Character'Val (Character'Pos ('0') + Ones);
      end Volume_Suffix;

      Is_Seven_Zip_Volume : constant Boolean := Ends_With (Source, ".7z.001");
      Payload_Path : constant String :=
        (if Is_Seven_Zip_Volume
         then Root & "/obj/check_all_payload_" & Id & ".7z.001"
         else Root & "/obj/check_all_payload_" & Id & ".bin");

      procedure Write_Corpus_Archive is
         File : Ada.Streams.Stream_IO.File_Type;
         Data : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Bytes'Length));
      begin
         Ada.Directories.Create_Path (Root & "/obj");
         if Is_Seven_Zip_Volume then
            declare
               Base : constant String :=
                 Payload_Path (Payload_Path'First .. Payload_Path'Last - 4);
               Status : Zlib.Status_Code := Zlib.Ok;
            begin
               for N in 1 .. 999 loop
                  declare
                     Path : constant String := Base & "." & Volume_Suffix (N);
                  begin
                     exit when N > 1 and then not Ada.Directories.Exists (Path);
                     if Ada.Directories.Exists (Path) then
                        Ada.Directories.Delete_File (Path);
                     end if;
                  end;
               end loop;

               Zlib.Write_Seven_Zip_Volumes
                 (Bytes, Base, Volume_Size => 40, Status => Status);
               if Status /= Zlib.Ok then
                  Fail
                    (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
                     & ": corpus " & Id & " 7z volume fixture write failed");
               end if;
            end;
            return;
         end if;

         for Index in Bytes'Range loop
            Data (Ada.Streams.Stream_Element_Offset (Index - Bytes'First + 1)) :=
              Ada.Streams.Stream_Element (Bytes (Index));
         end loop;
         Ada.Streams.Stream_IO.Create (File, Ada.Streams.Stream_IO.Out_File, Payload_Path);
         Ada.Streams.Stream_IO.Write (File, Data);
         Ada.Streams.Stream_IO.Close (File);
      end Write_Corpus_Archive;

      function Open_Corpus_Archive
        return Archive.Archives.Readers.Dispatch.Open_Result
      is
      begin
         if Is_Seven_Zip_Volume then
            Write_Corpus_Archive;
            return Archive.Archives.Readers.Dispatch.Open_File
              (Payload_Path,
               Max_Bytes   => 256 * 1_024 * 1_024,
               Source_Name => Source);
         end if;

         return Open_Dispatch (Bytes, Source);
      end Open_Corpus_Archive;

      Opened : constant Archive.Archives.Readers.Dispatch.Open_Result :=
        Open_Corpus_Archive;

      function First_Regular_Entry
        return Archive.Archives.Entries.Archive_Entry
      is
      begin
         for Raw_Id in 1 .. Archive.Archives.Index.Entry_Count (Opened.Index) loop
            declare
               Item : constant Archive.Archives.Entries.Archive_Entry :=
                 Archive.Archives.Index.Entry_For
                   (Opened.Index, Archive.Types.Entry_Id (Raw_Id));
            begin
               if not Item.Synthetic
                 and then Item.Kind = Archive.Archives.Entries.Regular_File
               then
                  return Item;
               end if;
            end;
         end loop;

         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " has no regular payload entry");
         return Archive.Archives.Entries.Archive_Entry'(others => <>);
      end First_Regular_Entry;
   begin
      if Opened.Status /= Expected_Status then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " archive open status mismatch"
            & ", expected " & Archive.Archives.Errors.Error_Code'Image (Expected_Status)
            & " got " & Archive.Archives.Errors.Error_Code'Image (Opened.Status));
      elsif Archive.Archives.Index.Physical_Count (Opened.Index) /= Expected_Entries then
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " physical entry count mismatch");
      end if;

      if Expected_Payload /= "" then
         declare
            procedure Ignore
              (Chunk : Zlib.Byte_Array;
               Continue : in out Boolean)
            is
            begin
               pragma Unreferenced (Chunk);
               Continue := True;
            end Ignore;

            Expected : constant Archive.Archives.Errors.Error_Code :=
              Parse_Error_Code (Expected_Payload);
            Payload : Archive.Archives.Readers.Dispatch.Stream_Result;
         begin
            Write_Corpus_Archive;
            Payload :=
              Archive.Archives.Readers.Dispatch.Stream_Payload_File
                (Payload_Path, Source, First_Regular_Entry, Ignore'Access);
            if Payload.Status /= Expected then
               Fail
                 (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
                  & ": corpus " & Id & " payload status mismatch"
                  & ", expected " & Archive.Archives.Errors.Error_Code'Image (Expected)
                  & " got " & Archive.Archives.Errors.Error_Code'Image (Payload.Status));
            end if;
         end;
      end if;
   exception
      when Constraint_Error =>
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": corpus " & Id & " has invalid numeric archive fields");
   end Check_Archive_Corpus_Case;

   procedure Check_Corpus_Line (Line : String; Line_Number : Positive) is
      Id   : constant String := Field_Value (Line, "id");
      Kind : constant String := Field_Value (Line, "kind");
   begin
      if Id = "" or else Kind = "" then
         Fail
           (Root & "/tests/fixtures/corpus.txt:"
            & Line_Number'Image & ": corpus entry has missing fields");
      elsif Kind = "path" then
         Check_Path_Corpus_Case (Line, Line_Number, Id);
      elsif Kind = "platform-key" then
         Check_Platform_Key_Corpus_Case (Line, Line_Number, Id);
      elsif Kind = "platform-collision" then
         Check_Platform_Collision_Corpus_Case (Line, Line_Number, Id);
      elsif Kind = "format" then
         Check_Format_Corpus_Case (Line, Line_Number, Id);
      elsif Kind = "archive" then
         Check_Archive_Corpus_Case (Line, Line_Number, Id);
      else
         Fail
           (Root & "/tests/fixtures/corpus.txt:" & Line_Number'Image
            & ": unknown corpus kind " & Kind);
      end if;
   end Check_Corpus_Line;

   procedure Check_Corpus is
      Manifest : constant String := Root & "/tests/fixtures/corpus.txt";
      File     : Ada.Text_IO.File_Type;
      Buffer   : String (1 .. 1024);
      Last     : Natural;
      Line_No  : Natural := 0;
      Count    : Natural := 0;
      Has_Path_Attack : Boolean := False;
      Has_Unsupported_Format : Boolean := False;
      Has_Tar : Boolean := False;
      Has_Tar_Gzip : Boolean := False;
      Has_Zip_Stored : Boolean := False;
      Has_Zip_Deflate : Boolean := False;
      Has_Gzip : Boolean := False;
      Has_Rar : Boolean := False;
      Has_Malformed : Boolean := False;
      Has_Platform_Collision : Boolean := False;
      Has_Zip_Unicode : Boolean := False;
      Has_Zip64_Overflow : Boolean := False;
      Has_Seven_Zip_Volume : Boolean := False;
   begin
      if not Ada.Directories.Exists (Manifest) then
         Fail (Manifest & ": corpus manifest is missing");
      end if;

      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Manifest);
      while not Ada.Text_IO.End_Of_File (File) loop
         Ada.Text_IO.Get_Line (File, Buffer, Last);
         Line_No := Line_No + 1;

         declare
            Line : constant String := Buffer (1 .. Last);
         begin
            if Last = 0 or else Line (Line'First) = '#' then
               null;
            elsif Has_Prefix (Line, "case ") then
               Check_Corpus_Line (Line, Positive (Line_No));
               declare
                  Id   : constant String := Field_Value (Line, "id");
                  Kind : constant String := Field_Value (Line, "kind");
               begin
                  if Kind = "path"
                    and then Field_Value (Line, "decision") = "Path_Blocked_Unsafe"
                  then
                     Has_Path_Attack := True;
                  elsif Kind = "format"
                    and then Field_Value (Line, "status") = "Recognized_Unsupported"
                  then
                     Has_Unsupported_Format := True;
                  elsif Kind = "archive"
                    and then Field_Value (Line, "open") = "Unsupported_Format"
                  then
                     Has_Unsupported_Format := True;
                  elsif Kind = "platform-collision" then
                     Has_Platform_Collision := True;
                  elsif Id = "archive-tar-basic" then
                     Has_Tar := True;
                  elsif Id = "archive-tar-gzip-basic" then
                     Has_Tar_Gzip := True;
                  elsif Id = "archive-zip-stored-basic" then
                     Has_Zip_Stored := True;
                  elsif Id = "archive-zip-deflate-basic" then
                     Has_Zip_Deflate := True;
                  elsif Id = "archive-gzip-basic" then
                     Has_Gzip := True;
                  elsif Id = "archive-rar-stored-basic" then
                     Has_Rar := True;
                  elsif Id = "archive-zip-unicode-path" then
                     Has_Zip_Unicode := True;
                  elsif Id = "archive-zip-zip64-too-large" then
                     Has_Zip64_Overflow := True;
                  elsif Id = "archive-seven-zip-volume" then
                     Has_Seven_Zip_Volume := True;
                  elsif Id = "archive-zip-truncated-central"
                    or else Id = "archive-gzip-truncated"
                    or else Id = "archive-tar-truncated"
                    or else Id = "archive-zip-bad-crc"
                  then
                     Has_Malformed := True;
                  end if;
               end;
               Count := Count + 1;
            else
               Fail (Manifest & ":" & Line_No'Image & ": unknown corpus record");
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (File);

      if Count < 12 then
         Fail (Manifest & ": corpus manifest has too few cases");
      elsif not Has_Path_Attack or else not Has_Unsupported_Format
        or else not Has_Tar or else not Has_Tar_Gzip or else not Has_Zip_Stored
        or else not Has_Zip_Deflate or else not Has_Gzip or else not Has_Rar
        or else not Has_Malformed
        or else not Has_Platform_Collision
        or else not Has_Zip_Unicode or else not Has_Zip64_Overflow
        or else not Has_Seven_Zip_Volume
      then
         Fail (Manifest & ": corpus manifest is missing required format/security breadth");
      end if;
   exception
      when others =>
         if Ada.Text_IO.Is_Open (File) then
            Ada.Text_IO.Close (File);
         end if;
         raise;
   end Check_Corpus;

   procedure Check_Persisted_Release_Report is
      Report_Path : constant String := Tests & "/obj/release-report.json";
      Report      : constant String := To_String (Read_Text_File (Report_Path));
   begin
      if Report'Length = 0 then
         Fail (Report_Path & ": persisted release report is missing or empty");
      elsif not Contains (Report, """package_input_count""") then
         Fail (Report_Path & ": release report is missing package input count");
      elsif not Contains (Report, """package_crc32_xor""") then
         Fail (Report_Path & ": release report is missing package checksum aggregate");
      elsif not Contains (Report, """mandatory_release_gates"":  20") then
         Fail (Report_Path & ": release report is missing mandatory gate count");
      elsif not Contains (Report, """enforced_release_gates"":  20") then
         Fail (Report_Path & ": release report is missing enforced gate count");
      elsif not Contains (Report, """release_gates""") then
         Fail (Report_Path & ": release report is missing gate matrix");
      elsif not Contains (Report, """malformed/security corpus""") then
         Fail (Report_Path & ": release report is missing corpus validation check");
      elsif not Contains (Report, """extraction security tests""") then
         Fail (Report_Path & ": release report is missing extraction security check");
      elsif not Contains (Report, """deterministic mutation tests""") then
         Fail (Report_Path & ": release report is missing deterministic mutation check");
      elsif not Contains (Report, """dependency/license manifests""") then
         Fail (Report_Path & ": release report is missing dependency/license check");
      elsif not Contains (Report, """id"": ""run_gnatprove""") then
         Fail (Report_Path & ": release report is missing GNATprove gate tracking");
      elsif not Contains (Report, """status"": ""enforced""") then
         Fail (Report_Path & ": release report is missing enforced gate status");
      elsif Contains (Report, """status"": ""tracked""") then
         Fail (Report_Path & ": release report still contains tracked gates");
      end if;
   end Check_Persisted_Release_Report;

begin
   if not Ada.Directories.Exists (Root & "/archive.gpr")
     or else not Ada.Directories.Exists (Tests & "/archive_tests.gpr")
   then
      Put_Line (Standard_Error, "check_all must be run from the archive root or tests directory");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   Project_Tools.Processes.Require_Command
     ("alr", "alr is required for the archive check_all workflow");
   Project_Tools.Processes.Require_Command
     ("gnatprove", "gnatprove is required for the archive release workflow");

   Check_Architecture;
   Check_Packaging;
   Check_Catalogs;
   Check_Locale_Catalogs;
   Check_Documentation;
   Check_Fixtures;
   Check_Corpus;
   Check_Dependency_Licenses;
   Run ("root build", Root, Alr, [1 => new String'("build")]);
   Run ("tests build", Tests, Alr,
        [1 => new String'("build"),
         2 => new String'("--"),
         3 => new String'("-f")]);
   Run ("AUnit tests", Tests, "./bin/archive_tests", []);
   Run ("integration tests", Tests, "./bin/archive_tests", []);
   Run ("headless smoke", Root, "./bin/archive", [1 => new String'("--headless-smoke")]);
   Run ("headless gui", Root, "./bin/archive", [1 => new String'("--headless-gui")]);
   Run ("root release build", Root, Alr,
        [1 => new String'("build"),
         2 => new String'("--release"),
         3 => new String'("--"),
         4 => new String'("-f")]);
   Run ("tests release build", Tests, Alr,
        [1 => new String'("build"),
         2 => new String'("--release"),
         3 => new String'("--"),
         4 => new String'("-f")]);
   --  GNATprove speed. -j0 uses every core (gnatprove defaults to one).
   --  Z3 goes first: it settles the nonlinear-arithmetic checks CVC5 can
   --  spend thousands of steps on, and CVC5 still follows for the rest;
   --  Alt-Ergo stays last, where its fast failures cost nothing.
   --  --memcached-server=file:<dir> (no server involved) keeps every proved
   --  result in the proof project's obj/gnatprove-cache and reuses it on
   --  later runs, so after an edit only the touched checks are proved again;
   --  CI saves and restores that folder between runs. The path must be
   --  absolute and must exist.
   Ada.Directories.Create_Path (Root & "/tests/proof/obj/gnatprove-cache");
   Run
     ("GNATprove",
      Root,
      Gnatprove,
      [1 => new String'("-P"),
       2 => new String'("tests/proof/archive_release_proof.gpr"),
       3 => new String'("-U"),
       4 => new String'("--level=0"),
       5 => new String'("--mode=check"),
       6 => new String'("-j0"),
       7 => new String'("--prover=z3,cvc5,altergo"),
       8 => new String'("--memcached-server=file:" & Root & "/tests/proof/obj/gnatprove-cache")]);
   Run ("packaged smoke test", Root, "./bin/archive", [1 => new String'("--headless-smoke")]);
   Run ("release report", Tests, "./bin/release_report", [1 => new String'("--check")]);
   Run
     ("persisted release report",
      Tests,
      "./bin/release_report",
      [1 => new String'("--write"), 2 => new String'("obj/release-report.json")]);
   Check_Persisted_Release_Report;
   Check_Release_Cleanliness;

   Put_Line ("archive check_all passed");
exception
   when Error : others =>
      Put_Line (Standard_Error, "archive check_all failed: " & Ada.Exceptions.Exception_Message (Error));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Check_All;
