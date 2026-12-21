with Ada.Directories;
with Ada.Strings.Unbounded;

with Guikit.Accessibility;
with Guikit.Command_Palette;
with Guikit.Item_Grid;
with Guikit.Mirroring;
with Guikit.Settings_Panel;
with Guikit.Utf8.Editing;

with Archive.Localization;
with Archive.Settings;

package body Archive.GUI_Runtime is
   use Ada.Strings.Unbounded;
   use type Archive.Types.Entry_Id;
   use type Archive.Types.Generation_Id;
   use type Archive.Commands.Command_Id;
   use type Archive.Model.Dialog_Kind;
   use type Archive.Model.Overlay_Kind;
   use type Archive.Extraction.Service.Extract_Status;
   use type Archive.Writes.Service.Save_Status;

   function Failure (Key : String) return Validation_Result is
   begin
      return (Ready => False, Reason_Key => To_Unbounded_String (Key));
   end Failure;

   procedure Initialize
     (Runtime : out Runtime_State;
      Locale  : String := "";
      Width   : Natural := 1280;
      Height  : Natural := 800)
   is
   begin
      Runtime := (others => <>);
      Archive.Model.Initialize (Runtime.App_Model);
      Runtime.Config :=
        (Width       => Width,
         Height      => Height,
         Locale      => To_Unbounded_String (Locale),
         Line_Height => Archive.UI.Default_Line_Height);
      Runtime.Open_Coord := new Archive.Operations.Opening.Coordinator;
      Runtime.Started := True;
   end Initialize;

   --  Whether nothing stands over the window that takes the keyboard first.
   function Shell_Has_Keyboard (Runtime : Runtime_State) return Boolean is
     (Archive.Model.Active_Dialog (Runtime.App_Model) = Archive.Model.No_Dialog
      and then Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.No_Overlay
      and then not Archive.Model.Toolbar_Overflow_Open (Runtime.App_Model));

   function Snapshot (Runtime : Runtime_State) return Archive.UI.Shell_Snapshot is
      Shell : Archive.UI.Shell_Snapshot := Archive.UI.Build_Shell (Runtime.App_Model, Runtime.Config);
   begin
      Shell.Filter_Editing := Runtime.Filter_Editing and then Shell_Has_Keyboard (Runtime);
      Shell.Filter_Cursor := Natural'Min (Runtime.Filter_Cursor, Length (Shell.Filter_Text));
      --  A list shorter than it was is not scrolled past its end.
      Shell.Content_Scroll := Natural'Min (Runtime.Content_Scroll, Archive.GUI_Frame.Content_Max_Scroll (Shell));
      --  A preview other than the one scrolled starts at its top.
      if Shell.Preview_Panel.Entry_Id = Runtime.Preview_Scroll_Entry
        and then Shell.Preview_Panel.Generation = Runtime.Preview_Scroll_Generation
      then
         Shell.Preview_Panel.Scroll := Runtime.Preview_Scroll;
      end if;
      return Shell;
   end Snapshot;

   procedure Follow_Focus (Runtime : in out Runtime_State) is
      Revision : constant Archive.Types.Generation_Id := Archive.Model.Revision (Runtime.App_Model);
   begin
      if Revision = Runtime.Followed_Revision then
         return;
      end if;
      Runtime.Followed_Revision := Revision;
      declare
         Focused   : constant Archive.Types.Entry_Id := Archive.Model.Focused_Entry (Runtime.App_Model);
         Directory : constant Archive.Types.Entry_Id := Archive.Model.Current_Directory (Runtime.App_Model);
         Before    : constant Natural := Runtime.Content_Scroll;
      begin
         if Focused = Runtime.Followed_Entry and then Directory = Runtime.Followed_Directory then
            return;
         end if;
         if Directory /= Runtime.Followed_Directory then
            Runtime.Content_Scroll := 0;
         end if;
         Runtime.Followed_Entry := Focused;
         Runtime.Followed_Directory := Directory;
         declare
            Shell : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
         begin
            Runtime.Content_Scroll := Shell.Content_Scroll;
            for Position in 1 .. Natural (Shell.Content_Rows.Length) loop
               if Shell.Content_Rows.Element (Position).Focused then
                  Runtime.Content_Scroll := Archive.GUI_Frame.Content_Scroll_Revealing (Shell, Position);
                  exit;
               end if;
            end loop;
         end;
         if Runtime.Content_Scroll /= Before then
            Runtime.View_Changes := Runtime.View_Changes + 1;
         end if;
      end;
   end Follow_Focus;

   --  Up, Down, Page Up, Page Down, Home and End scroll a text preview that
   --  has the keyboard and more than it shows. Handled says whether Key did.
   procedure Preview_Key
     (Runtime : in out Runtime_State;
      Key     : Guikit.Input.Key_Code;
      Handled : out Boolean)
   is
      use type Guikit.Input.Key_Code;
      use type Archive.Model.Focus_Region;
   begin
      Handled := False;
      if Key not in Guikit.Input.Key_Up | Guikit.Input.Key_Down | Guikit.Input.Key_Page_Up
                    | Guikit.Input.Key_Page_Down | Guikit.Input.Key_Home | Guikit.Input.Key_End
        or else Runtime.Filter_Editing
        or else not Shell_Has_Keyboard (Runtime)
        or else Archive.Model.Current_Focus (Runtime.App_Model) /= Archive.Model.Preview_Focus
      then
         return;
      end if;
      declare
         Shell  : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
         Most   : constant Natural := Archive.GUI_Frame.Preview_Max_Scroll (Shell);
         Page   : constant Natural := Natural'Max (1, Archive.GUI_Frame.Preview_Page_Rows (Shell));
         Now    : constant Natural := Natural'Min (Shell.Preview_Panel.Scroll, Most);
         Target : constant Natural :=
           (if Key = Guikit.Input.Key_Up then (if Now > 0 then Now - 1 else 0)
            elsif Key = Guikit.Input.Key_Down then Natural'Min (Now + 1, Most)
            elsif Key = Guikit.Input.Key_Page_Up then (if Now > Page then Now - Page else 0)
            elsif Key = Guikit.Input.Key_Page_Down then Natural'Min (Now + Page, Most)
            elsif Key = Guikit.Input.Key_Home then 0
            else Most);
      begin
         if Most = 0 then
            return;
         end if;
         Handled := True;
         Runtime.Preview_Scroll_Entry := Shell.Preview_Panel.Entry_Id;
         Runtime.Preview_Scroll_Generation := Shell.Preview_Panel.Generation;
         Runtime.Preview_Scroll := Target;
         if Target /= Now then
            Runtime.View_Changes := Runtime.View_Changes + 1;
         end if;
      end;
   end Preview_Key;

   procedure Scrolled
     (Runtime : in out Runtime_State;
      X, Y    : Integer;
      Rows    : Integer)
   is
   begin
      if Rows = 0 or else not Shell_Has_Keyboard (Runtime) then
         return;
      end if;
      declare
         Shell  : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
         Now    : constant Natural := Shell.Preview_Panel.Scroll;
         Target : Natural;
      begin
         if Archive.GUI_Frame.Over_Preview (Shell, X, Y) then
            null;
         elsif Archive.GUI_Frame.Over_Content (Shell, X, Y) then
            --  The list moves by whole rows: about as far as the rows of
            --  text the wheel turned, and a row at least.
            declare
               Step  : constant Positive := Archive.GUI_Frame.Content_Row_Step (Shell);
               Turn  : constant Natural :=
                 Natural'Max (1, abs Rows * Archive.UI.Default_Line_Height / Step) * Step;
               Most  : constant Natural := Archive.GUI_Frame.Content_Max_Scroll (Shell);
               Here  : constant Natural := Shell.Content_Scroll;
               There : constant Natural :=
                 (if Rows < 0 then (if Here > Turn then Here - Turn else 0) else Natural'Min (Here + Turn, Most));
            begin
               if There /= Here then
                  Runtime.Content_Scroll := There;
                  Runtime.View_Changes := Runtime.View_Changes + 1;
               end if;
            end;
            return;
         else
            return;
         end if;
         Target :=
           (if Rows < 0 then (if Now > -Rows then Now + Rows else 0)
            else Natural'Min (Now + Rows, Archive.GUI_Frame.Preview_Max_Scroll (Shell)));
         Runtime.Preview_Scroll_Entry := Shell.Preview_Panel.Entry_Id;
         Runtime.Preview_Scroll_Generation := Shell.Preview_Panel.Generation;
         if Target /= Now then
            Runtime.Preview_Scroll := Target;
            Runtime.View_Changes := Runtime.View_Changes + 1;
         else
            Runtime.Preview_Scroll := Now;
         end if;
      end;
   end Scrolled;

   function Render_Frame (Runtime : Runtime_State) return Archive.GUI_Frame.Frame is
      Shell : Archive.UI.Shell_Snapshot := Snapshot (Runtime);
   begin
      Shell.Pointer_X := Runtime.Pointer_X;
      Shell.Pointer_Y := Runtime.Pointer_Y;
      Shell.Pointer_Rested := Runtime.Pointer_Rested;
      return Archive.GUI_Frame.Build (Shell);
   end Render_Frame;

   --  What the pointer is over, as far as a frame shows it: a toolbar button,
   --  a folder of the path bar or a cell of the view switcher, each numbered
   --  apart, 0 for anything else.
   function Hover_Target (Runtime : Runtime_State; X, Y : Integer) return Natural is
      Shell : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
      Index : Natural := 0;
   begin
      if X < 0 or else Y < 0 then
         return 0;
      end if;
      if Y < Shell.Layout.Toolbar_H then
         for Button of Archive.GUI_Frame.Toolbar_Buttons (Shell, Runtime.Config.Width) loop
            Index := Index + 1;
            if X >= Button.X and then X < Button.X + Button.Width
              and then Y >= Button.Y and then Y < Button.Y + Button.Height
            then
               return Index;
            end if;
         end loop;
         Index := 100;
         for Crumb of Archive.GUI_Frame.Path_Crumbs (Shell, Runtime.Config.Width) loop
            Index := Index + 1;
            if X >= Crumb.X and then X < Crumb.X + Crumb.Width
              and then Y >= Crumb.Y and then Y < Crumb.Y + Crumb.Height
            then
               return Index;
            end if;
         end loop;
      elsif Y >= Shell.Layout.Status_Y then
         declare
            Command : constant Archive.Commands.Command_Id := Archive.GUI_Frame.View_Command_At (Shell, X, Y);
         begin
            if Command /= Archive.Commands.No_Command then
               return 1000 + Archive.Commands.Command_Id'Pos (Command);
            end if;
         end;
      end if;
      return 0;
   end Hover_Target;

   procedure Pointer_Moved
     (Runtime : in out Runtime_State;
      X, Y    : Integer;
      Rested  : Boolean;
      Changed : out Boolean)
   is
      Before : constant Natural := Hover_Target (Runtime, Runtime.Pointer_X, Runtime.Pointer_Y);
      After  : constant Natural := Hover_Target (Runtime, X, Y);
   begin
      --  Only what a frame shows counts: the control under the pointer, and
      --  whether its tooltip is up.
      Changed := Before /= After or else (After /= 0 and then Rested /= Runtime.Pointer_Rested);
      Runtime.Pointer_X := X;
      Runtime.Pointer_Y := Y;
      Runtime.Pointer_Rested := Rested;
   end Pointer_Moved;

   function Model (Runtime : Runtime_State) return Archive.Model.Application_Model is
   begin
      return Runtime.App_Model;
   end Model;

   function Revision (Runtime : Runtime_State) return Archive.Types.Generation_Id is
   begin
      --  Both only grow, so their sum changes when either does.
      return Archive.Model.Revision (Runtime.App_Model) + Runtime.View_Changes;
   end Revision;

   function Copy_Count (Runtime : Runtime_State) return Natural is (Archive.Model.Copy_Count (Runtime.App_Model));

   function Last_Copy_Text (Runtime : Runtime_State) return String is
     (Archive.Model.Last_Copy_Text (Runtime.App_Model));

   function Editing_Text (Runtime : Runtime_State) return Boolean is
     (Archive.UI.Dialog_Takes_Path (Archive.Model.Active_Dialog (Runtime.App_Model))
      or else Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.Command_Palette_Overlay
      or else (Runtime.Filter_Editing and then Shell_Has_Keyboard (Runtime)));

   procedure Start_Open_Archive
     (Runtime : in out Runtime_State;
      Path    : String)
   is
   begin
      if Runtime.Open_Coord = null then
         Runtime.Open_Coord := new Archive.Operations.Opening.Coordinator;
      end if;
      Archive.Operations.Opening.Start_Open (Runtime.Open_Coord.all, Runtime.App_Model, Path);
   end Start_Open_Archive;

   function Drain_Operations
     (Runtime : in out Runtime_State)
      return Archive.Operations.Opening.Drain_Result
   is
      Result : Archive.Operations.Opening.Drain_Result;
   begin
      if Runtime.Open_Coord = null then
         return Result;
      end if;
      Archive.Operations.Opening.Drain_Events (Runtime.Open_Coord.all, Runtime.App_Model, Result);
      return Result;
   end Drain_Operations;

   function Open_Operation_Status
     (Runtime : Runtime_State)
      return Archive.Operations.Opening.Operation_Status
   is
   begin
      if Runtime.Open_Coord = null then
         return Archive.Operations.Opening.Operation_Idle;
      else
         return Archive.Operations.Opening.Last_Status (Runtime.Open_Coord.all);
      end if;
   end Open_Operation_Status;

   function Validate (Runtime : Runtime_State) return Validation_Result is
      Shell : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
      Frame_Check : constant Archive.GUI_Frame.Frame_Validation :=
        Archive.GUI_Frame.Validate (Archive.GUI_Frame.Build (Shell));
   begin
      if not Runtime.Started then
         return Failure ("runtime.not_started");
      elsif Length (Shell.Title) = 0 then
         return Failure ("runtime.missing_title");
      elsif Shell.Layout.Content_W = 0 or else Shell.Layout.Content_H = 0 then
         return Failure ("runtime.invalid_content_layout");
      elsif Natural (Shell.Menus.Sections.Length) = 0 then
         return Failure ("runtime.missing_menus");
      elsif Natural (Shell.Toolbar.Commands.Length) = 0 then
         return Failure ("runtime.missing_toolbar");
      elsif not Shell.Content_View.Virtualized then
         return Failure ("runtime.content_not_virtualized");
      elsif Length (Shell.Status_Bar.Accessible_Name) = 0 then
         return Failure ("runtime.missing_status_accessibility");
      elsif not Frame_Check.Valid then
         return Failure ("runtime.invalid_frame");
      else
         return (Ready => True, Reason_Key => To_Unbounded_String ("runtime.ready"));
      end if;
   end Validate;

   procedure Resize
     (Runtime : in out Runtime_State;
      Width   : Natural;
      Height  : Natural)
   is
   begin
      Runtime.Config.Width := Width;
      Runtime.Config.Height := Height;
   end Resize;

   function Dispatch_Command
     (Runtime : in out Runtime_State;
      Command : Archive.Commands.Command_Id;
      Source  : Archive.UI.Dispatch_Source)
      return Archive.UI.Dispatch_Result
   is
   begin
      return Archive.UI.Dispatch_Command (Runtime.App_Model, Command, Source);
   end Dispatch_Command;

   function Dispatch_Shortcut
     (Runtime   : in out Runtime_State;
      Key       : Guikit.Input.Key_Code;
      Modifiers : Guikit.Input.Modifier_Set)
      return Archive.UI.Dispatch_Result
   is
   begin
      return Archive.UI.Dispatch_Shortcut (Runtime.App_Model, Key, Modifiers);
   end Dispatch_Shortcut;

   function Execute_Palette_Command
     (Runtime    : in out Runtime_State;
      Identifier : String)
      return Archive.UI.Dispatch_Result
   is
      Id : constant Archive.Commands.Command_Id :=
        Archive.Commands.Id_For_Identifier (Identifier);
      Result : Archive.UI.Dispatch_Result;
   begin
      if Id = Archive.Commands.No_Command then
         Archive.Model.Publish_Notification
           (Runtime.App_Model,
            Archive.Model.Warning_Notification,
            "ui.notification.command_unavailable");
         return
           (Matched  => False,
            Accepted => False,
            Command  => Archive.Commands.No_Command);
      end if;

      Result := Archive.UI.Dispatch_Command
        (Runtime.App_Model, Id, Archive.UI.Command_Palette_Source);
      if Result.Accepted then
         Archive.Model.Close_Overlay (Runtime.App_Model);
      end if;
      return Result;
   end Execute_Palette_Command;

   procedure Complete_Open_Dialog
     (Runtime : in out Runtime_State;
      Path    : String)
   is
   begin
      Archive.Model.Close_Dialog (Runtime.App_Model);
      Start_Open_Archive (Runtime, Path);
   end Complete_Open_Dialog;

   procedure Complete_Add_File_Dialog
     (Runtime     : in out Runtime_State;
      Host_Source : String;
      Target_Path : String)
   is
   begin
      Archive.Model.Plan_Add_File (Runtime.App_Model, Host_Source, Target_Path);
      Archive.Model.Close_Dialog (Runtime.App_Model);
   end Complete_Add_File_Dialog;

   procedure Complete_Add_Directory_Dialog
     (Runtime     : in out Runtime_State;
      Host_Source : String;
      Target_Path : String)
   is
   begin
      Archive.Model.Plan_Add_Directory (Runtime.App_Model, Host_Source, Target_Path);
      Archive.Model.Close_Dialog (Runtime.App_Model);
   end Complete_Add_Directory_Dialog;

   procedure Complete_Replace_File_Dialog
     (Runtime     : in out Runtime_State;
      Host_Source : String)
   is
   begin
      Archive.Model.Plan_Selected_Replacement (Runtime.App_Model, Host_Source);
      Archive.Model.Close_Dialog (Runtime.App_Model);
   end Complete_Replace_File_Dialog;

   procedure Complete_Rename_Dialog
     (Runtime          : in out Runtime_State;
      Replacement_Path : String)
   is
   begin
      Archive.Model.Plan_Selected_Rename (Runtime.App_Model, Replacement_Path);
      Archive.Model.Close_Dialog (Runtime.App_Model);
   end Complete_Rename_Dialog;

   function Complete_Save_As_Dialog
     (Runtime     : in out Runtime_State;
      Destination : String;
      Method      : Archive.Writes.Dispatch.Zip_Method :=
        Archive.Writes.Dispatch.Zip_Deflate_Method;
      Overwrite   : Boolean := False)
      return Archive.Writes.Service.Save_Result
   is
      Result : constant Archive.Writes.Service.Save_Result :=
        Archive.Writes.Service.Save_As
          (Runtime.App_Model, Destination, Method, Overwrite);
   begin
      if Result.Status = Archive.Writes.Service.Save_Completed then
         Archive.Model.Close_Dialog (Runtime.App_Model);
      end if;
      return Result;
   end Complete_Save_As_Dialog;

   function Complete_Extraction_Dialog
     (Runtime          : in out Runtime_State;
      Destination_Root : String;
      Overwrite        : Boolean := False;
      Check_Identity   : Boolean := True)
      return Archive.Extraction.Service.Extract_Result
   is
      Result : constant Archive.Extraction.Service.Extract_Result :=
        Archive.Extraction.Service.Extract_Planned
          (Runtime.App_Model, Destination_Root, Overwrite, Check_Identity);
   begin
      if Result.Status = Archive.Extraction.Service.Extract_Completed then
         Archive.Model.Close_Dialog (Runtime.App_Model);
      end if;
      return Result;
   end Complete_Extraction_Dialog;

   --  Edit the dialog's path field from the keyboard, as files' text fields
   --  are edited: the caret moves by character (a code point and the marks
   --  after it) or, with Ctrl, by word; Home and End go to the ends;
   --  Backspace and Delete remove a character or, with Ctrl, a word.
   --  Returns False for a key the field does not take.
   function Edit_Dialog_Field
     (Runtime : in out Runtime_State;
      Key     : Guikit.Input.Key_Code;
      By_Word : Boolean)
      return Boolean
   is
      use type Guikit.Input.Key_Code;
      Text     : constant String := Archive.Model.Dialog_Text (Runtime.App_Model);
      Cursor   : constant Natural := Archive.Model.Dialog_Cursor (Runtime.App_Model);
      New_Text : Unbounded_String;
      Caret    : Natural := Cursor;
   begin
      case Key is
         when Guikit.Input.Key_Left =>
            Caret :=
              (if By_Word then Guikit.Utf8.Editing.Previous_Word_Boundary (Text, Cursor)
               else Guikit.Utf8.Editing.Previous_Boundary (Text, Cursor));
         when Guikit.Input.Key_Right =>
            Caret :=
              (if By_Word then Guikit.Utf8.Editing.Next_Word_Boundary (Text, Cursor)
               else Guikit.Utf8.Editing.Next_Boundary (Text, Cursor));
         when Guikit.Input.Key_Home =>
            Caret := 0;
         when Guikit.Input.Key_End =>
            Caret := Text'Length;
         when Guikit.Input.Key_Backspace | Guikit.Input.Key_Delete =>
            Guikit.Utf8.Editing.Delete_At
              (Text, Cursor, Backward => Key = Guikit.Input.Key_Backspace, By_Word => By_Word,
               New_Text => New_Text, New_Cursor => Caret);
            Archive.Model.Set_Dialog_Text (Runtime.App_Model, To_String (New_Text), Caret);
            return True;
         when others =>
            return False;
      end case;
      Archive.Model.Set_Dialog_Text (Runtime.App_Model, Text, Caret);
      return True;
   end Edit_Dialog_Field;

   --  The palette's query without its last character (or, By_Word, word).
   function Query_Without_Last (Text : String; By_Word : Boolean) return String is
      New_Text : Unbounded_String;
      Caret    : Natural;
   begin
      Guikit.Utf8.Editing.Delete_At (Text, Text'Length, True, By_Word, New_Text, Caret);
      return To_String (New_Text);
   end Query_Without_Last;

   --  Answer the open path dialog with the typed path.
   procedure Commit_Dialog (Runtime : in out Runtime_State) is
      Path : constant String := Archive.Model.Dialog_Text (Runtime.App_Model);

      function Leaf return String is
        (if Ada.Directories.Simple_Name (Path) = "" then Path else Ada.Directories.Simple_Name (Path));
   begin
      if Path = "" then
         return;
      end if;
      case Archive.Model.Active_Dialog (Runtime.App_Model) is
         when Archive.Model.Open_Archive_Dialog =>
            Complete_Open_Dialog (Runtime, Path);
         when Archive.Model.Add_Files_Dialog =>
            Complete_Add_File_Dialog (Runtime, Path, Leaf);
         when Archive.Model.Add_Directory_Dialog =>
            Complete_Add_Directory_Dialog (Runtime, Path, Leaf);
         when Archive.Model.Replace_File_Dialog =>
            Complete_Replace_File_Dialog (Runtime, Path);
         when Archive.Model.Rename_Entry_Dialog =>
            Complete_Rename_Dialog (Runtime, Path);
         when Archive.Model.Extract_Destination_Dialog =>
            declare
               Ignored : constant Archive.Extraction.Service.Extract_Result :=
                 Complete_Extraction_Dialog (Runtime, Path);
            begin
               null;  --  the model reports how it went
            end;
         when Archive.Model.Save_As_Dialog =>
            declare
               Ignored : constant Archive.Writes.Service.Save_Result :=
                 Complete_Save_As_Dialog (Runtime, Path);
            begin
               null;  --  the model reports how it went
            end;
         when others =>
            null;
      end case;
   exception
      when Ada.Directories.Name_Error =>
         null;  --  not a path at all; the dialog stays open to be corrected
   end Commit_Dialog;

   --  Run the palette's highlighted command, as the frame shows it.
   procedure Run_Palette_Selection (Runtime : in out Runtime_State) is
      Palette : constant Guikit.Command_Palette.Palette :=
        Archive.GUI_Frame.Command_Palette_For (Snapshot (Runtime));
      Results : constant Guikit.Command_Palette.Command_Vectors.Vector :=
        Guikit.Command_Palette.Results (Palette);
      Index   : constant Natural := Guikit.Command_Palette.Selected_Index (Palette);
   begin
      if Index in 1 .. Natural (Results.Length) then
         declare
            Ignored : constant Archive.UI.Dispatch_Result :=
              Execute_Palette_Command (Runtime, To_String (Results.Element (Index).Identifier));
         begin
            null;
         end;
      end if;
   end Run_Palette_Selection;

   function Font_Setting (Runtime : Runtime_State) return String is
     (To_String (Archive.Model.Effective_Settings (Runtime.App_Model).Font_Path));

   procedure Apply_Setting
     (Runtime : in out Runtime_State;
      Key     : String;
      Value   : String)
   is
      Settings : Archive.Settings.Settings_Model := Archive.Model.Effective_Settings (Runtime.App_Model);
      On       : constant Boolean := Value = "true";
   begin
      if Key = "default_view" then
         declare
            Parsed : Boolean;
            Mode   : constant Archive.Types.View_Mode := Archive.Settings.Parse_View_Mode (Value, Parsed);
         begin
            if not Parsed then
               return;
            end if;
            Settings.Default_View := Mode;
            Archive.Model.Set_View_Mode (Runtime.App_Model, Mode);
         end;
      elsif Key = "directories_first" then
         Settings.Directories_First := On;
      elsif Key = "preview_visible" then
         Settings.Preview_Visible := On;
      elsif Key = "toolbar_visible" then
         Settings.Toolbar_Visible := On;
      elsif Key = "status_bar_visible" then
         Settings.Status_Bar_Visible := On;
      elsif Key = "font" then
         Settings.Font_Path := To_Unbounded_String (Value);
      else
         return;
      end if;
      Archive.Model.Apply_Settings (Runtime.App_Model, Settings);
   end Apply_Setting;

   procedure Key_Pressed
     (Runtime   : in out Runtime_State;
      Key       : Guikit.Input.Key_Code;
      Modifiers : Guikit.Input.Modifier_Set)
   is
      use type Guikit.Input.Key_Code;
      use type Guikit.Input.Modifier_Set;
      Plain   : constant Boolean := Modifiers = Guikit.Input.No_Modifiers;
      Control_Only : constant Guikit.Input.Modifier_Set :=
        [Guikit.Input.Control_Key => True, others => False];
      Ignored : Archive.UI.Dispatch_Result;
   begin
      --  A text preview with the keyboard scrolls by the keys that move.
      if Plain then
         declare
            Handled : Boolean;
         begin
            Preview_Key (Runtime, Key, Handled);
            if Handled then
               return;
            end if;
         end;
      end if;

      if Archive.Model.Toolbar_Overflow_Open (Runtime.App_Model) and then Key = Guikit.Input.Key_Escape then
         Archive.Model.Set_Toolbar_Overflow_Open (Runtime.App_Model, False);
         return;
      end if;

      --  The settings panel: fields, sections and values from the keyboard.
      if Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.Settings_Overlay
        and then Key /= Guikit.Input.Key_Escape
      then
         declare
            use type Guikit.Settings_Panel.Change_Kind;
            Panel : Guikit.Settings_Panel.Panel := Archive.GUI_Frame.Settings_Panel_For (Snapshot (Runtime));
            Ctrl  : constant Boolean := Modifiers (Guikit.Input.Control_Key);
            Shift : constant Boolean := Modifiers (Guikit.Input.Shift_Key);
            Handled : Boolean := True;
         begin
            case Key is
               when Guikit.Input.Key_Up =>
                  Guikit.Settings_Panel.Move_Focus (Panel, -1);
               when Guikit.Input.Key_Down =>
                  Guikit.Settings_Panel.Move_Focus (Panel, 1);
               when Guikit.Input.Key_Tab =>
                  if Ctrl then
                     declare
                        Count  : constant Natural := Guikit.Settings_Panel.Section_Count (Panel);
                        Active : constant Natural := Guikit.Settings_Panel.Active_Section (Panel);
                     begin
                        if Count > 0 then
                           Guikit.Settings_Panel.Set_Active_Section
                             (Panel,
                              (if Shift then (if Active <= 1 then Count else Active - 1)
                               else (if Active >= Count then 1 else Active + 1)));
                        end if;
                     end;
                  else
                     Guikit.Settings_Panel.Move_Focus (Panel, (if Shift then -1 else 1));
                  end if;
               when Guikit.Input.Key_Left | Guikit.Input.Key_Right | Guikit.Input.Key_Space =>
                  Guikit.Settings_Panel.Cycle_Choice (Panel, Forward => Key /= Guikit.Input.Key_Left);
                  declare
                     Change : constant Guikit.Settings_Panel.Change := Guikit.Settings_Panel.Take_Change (Panel);
                  begin
                     if Change.Kind = Guikit.Settings_Panel.Value_Changed then
                        Apply_Setting (Runtime, To_String (Change.Key), To_String (Change.Value));
                     end if;
                  end;
               when others =>
                  Handled := False;
            end case;
            if Handled then
               Archive.Model.Set_Settings_Place
                 (Runtime.App_Model,
                  Guikit.Settings_Panel.Active_Section (Panel),
                  Guikit.Settings_Panel.Focused_Key (Panel));
               return;
            end if;
         end;
      end if;
      if Archive.UI.Dialog_Takes_Path (Archive.Model.Active_Dialog (Runtime.App_Model))
        and then (Plain or else Modifiers = Control_Only)
      then
         if Key = Guikit.Input.Key_Return and then Plain then
            Commit_Dialog (Runtime);
            return;
         elsif Edit_Dialog_Field (Runtime, Key, By_Word => not Plain) then
            return;
         end if;
      elsif Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.Command_Palette_Overlay
        and then (Plain or else (Modifiers = Control_Only and then Key = Guikit.Input.Key_Backspace))
      then
         case Key is
            when Guikit.Input.Key_Backspace =>
               Archive.Model.Set_Command_Palette_Filter
                 (Runtime.App_Model,
                  Query_Without_Last (Archive.Model.Command_Palette_Filter (Runtime.App_Model), By_Word => not Plain));
               return;
            when Guikit.Input.Key_Up =>
               Archive.Model.Move_Command_Palette_Selection (Runtime.App_Model, -1);
               return;
            when Guikit.Input.Key_Down =>
               Archive.Model.Move_Command_Palette_Selection (Runtime.App_Model, 1);
               return;
            when Guikit.Input.Key_Return =>
               Run_Palette_Selection (Runtime);
               return;
            when others =>
               null;
         end case;
      end if;
      if Shell_Has_Keyboard (Runtime) then
         if Key = Guikit.Input.Key_F and then Modifiers = Control_Only then
            Runtime.Filter_Editing := True;
            Runtime.Filter_Cursor := Archive.Model.Filter_Text (Runtime.App_Model)'Length;
            return;
         elsif Runtime.Filter_Editing and then (Plain or else Modifiers = Control_Only) then
            declare
               Text     : constant String := Archive.Model.Filter_Text (Runtime.App_Model);
               Cursor   : constant Natural := Natural'Min (Runtime.Filter_Cursor, Text'Length);
               By_Word  : constant Boolean := not Plain;
               New_Text : Unbounded_String;
               Caret    : Natural := Cursor;
            begin
               case Key is
                  when Guikit.Input.Key_Escape =>
                     if Text /= "" then
                        Archive.Model.Set_Filter (Runtime.App_Model, "");
                        Runtime.Filter_Cursor := 0;
                     else
                        Runtime.Filter_Editing := False;
                     end if;
                     return;
                  when Guikit.Input.Key_Return | Guikit.Input.Key_Tab =>
                     Runtime.Filter_Editing := False;
                     return;
                  when Guikit.Input.Key_Left =>
                     Runtime.Filter_Cursor :=
                       (if By_Word then Guikit.Utf8.Editing.Previous_Word_Boundary (Text, Cursor)
                        else Guikit.Utf8.Editing.Previous_Boundary (Text, Cursor));
                     return;
                  when Guikit.Input.Key_Right =>
                     Runtime.Filter_Cursor :=
                       (if By_Word then Guikit.Utf8.Editing.Next_Word_Boundary (Text, Cursor)
                        else Guikit.Utf8.Editing.Next_Boundary (Text, Cursor));
                     return;
                  when Guikit.Input.Key_Home =>
                     Runtime.Filter_Cursor := 0;
                     return;
                  when Guikit.Input.Key_End =>
                     Runtime.Filter_Cursor := Text'Length;
                     return;
                  when Guikit.Input.Key_Backspace | Guikit.Input.Key_Delete =>
                     Guikit.Utf8.Editing.Delete_At
                       (Text, Cursor, Backward => Key = Guikit.Input.Key_Backspace, By_Word => By_Word,
                        New_Text => New_Text, New_Cursor => Caret);
                     Archive.Model.Set_Filter (Runtime.App_Model, To_String (New_Text));
                     Runtime.Filter_Cursor := Caret;
                     return;
                  when Guikit.Input.Key_Space =>
                     --  The space itself arrives as typed text.
                     return;
                  when others =>
                     null;
               end case;
            end;
         end if;
      end if;
      Ignored := Dispatch_Shortcut (Runtime, Key, Modifiers);
   end Key_Pressed;

   procedure Text_Typed
     (Runtime : in out Runtime_State;
      Text    : String) is
   begin
      if Archive.UI.Dialog_Takes_Path (Archive.Model.Active_Dialog (Runtime.App_Model)) then
         declare
            Cursor : constant Natural := Archive.Model.Dialog_Cursor (Runtime.App_Model);
         begin
            Archive.Model.Set_Dialog_Text
              (Runtime.App_Model,
               Guikit.Utf8.Editing.Insert_At (Archive.Model.Dialog_Text (Runtime.App_Model), Cursor, Text),
               Cursor + Text'Length);
         end;
      elsif Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.Command_Palette_Overlay then
         Archive.Model.Set_Command_Palette_Filter
           (Runtime.App_Model, Archive.Model.Command_Palette_Filter (Runtime.App_Model) & Text);
      elsif Runtime.Filter_Editing and then Shell_Has_Keyboard (Runtime) then
         declare
            Old    : constant String := Archive.Model.Filter_Text (Runtime.App_Model);
            Cursor : constant Natural := Natural'Min (Runtime.Filter_Cursor, Old'Length);
         begin
            Archive.Model.Set_Filter (Runtime.App_Model, Guikit.Utf8.Editing.Insert_At (Old, Cursor, Text));
            Runtime.Filter_Cursor := Cursor + Text'Length;
         end;
      end if;
   end Text_Typed;

   --  Apply one changed settings control to the model's settings.

   procedure Clicked
     (Runtime   : in out Runtime_State;
      X, Y      : Integer;
      Double    : Boolean := False;
      Modifiers : Guikit.Input.Modifier_Set := Guikit.Input.No_Modifiers)
   is
      use type Guikit.Settings_Panel.Change_Kind;
      Shell : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
   begin
      if Archive.Model.Active_Dialog (Runtime.App_Model) /= Archive.Model.No_Dialog then
         return;  --  a modal dialog answers to the keyboard
      elsif Archive.Model.Toolbar_Overflow_Open (Runtime.App_Model) then
         --  The overflow menu takes the click: a row runs its command, and
         --  any click closes the menu.
         Archive.Model.Set_Toolbar_Overflow_Open (Runtime.App_Model, False);
         for Row of Archive.GUI_Frame.Toolbar_Overflow_Rows (Shell, Runtime.Config.Width) loop
            if X >= Row.X and then X < Row.X + Row.Width
              and then Y >= Row.Y and then Y < Row.Y + Row.Height
              and then Row.Enabled
            then
               declare
                  Ignored : constant Archive.UI.Dispatch_Result :=
                    Dispatch_Command (Runtime, Row.Command, Archive.UI.Toolbar_Source);
               begin
                  null;
               end;
            end if;
         end loop;
         return;
      elsif Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.Settings_Overlay then
         declare
            Panel : Guikit.Settings_Panel.Panel := Archive.GUI_Frame.Settings_Panel_For (Shell);
            Rects : Guikit.Draw.Rectangle_Command_Vectors.Vector;
            Text  : Guikit.Draw.Text_Command_Vectors.Vector;
            Nodes : Guikit.Draw.Accessibility_Node_Vectors.Vector;
            Box_X, Box_Y, Box_W, Box_H : Natural;
         begin
            --  Lay the panel out as drawn, then let it hit-test the click.
            Archive.GUI_Frame.Settings_Panel_Box
              (Runtime.Config.Width, Runtime.Config.Height, Box_X, Box_Y, Box_W, Box_H);
            Guikit.Settings_Panel.Build_Frame
              (Panel, Box_X, Box_Y, Box_W, Box_H, Runtime.Config.Width, Runtime.Config.Height,
               True, -1, -1, Rects, Text, Nodes);
            if Guikit.Settings_Panel.Click (Panel, X, Y) then
               declare
                  Change : constant Guikit.Settings_Panel.Change := Guikit.Settings_Panel.Take_Change (Panel);
               begin
                  if Change.Kind = Guikit.Settings_Panel.Value_Changed then
                     Apply_Setting (Runtime, To_String (Change.Key), To_String (Change.Value));
                  end if;
               end;
            end if;
         end;
         return;
      elsif Archive.Model.Active_Overlay (Runtime.App_Model) = Archive.Model.Command_Palette_Overlay then
         declare
            Palette : Guikit.Command_Palette.Palette := Archive.GUI_Frame.Command_Palette_For (Shell);
            Rects   : Guikit.Draw.Rectangle_Command_Vectors.Vector;
            Text    : Guikit.Draw.Text_Command_Vectors.Vector;
            Icons   : Guikit.Draw.Icon_Command_Vectors.Vector;
            Nodes   : Guikit.Draw.Accessibility_Node_Vectors.Vector;
            Box_X, Box_Y, Box_W, Box_H : Natural;
         begin
            --  Lay the palette out as drawn, then let it hit-test the click.
            Archive.GUI_Frame.Command_Palette_Box
              (Runtime.Config.Width, Runtime.Config.Height, Box_X, Box_Y, Box_W, Box_H);
            Guikit.Command_Palette.Build_Frame
              (Palette, Box_X, Box_Y, Box_W, Box_H, Runtime.Config.Width, Runtime.Config.Height,
               True, -1, -1, Rects, Text, Icons, Nodes);
            if Guikit.Command_Palette.Click (Palette, X, Y) then
               declare
                  Results : constant Guikit.Command_Palette.Command_Vectors.Vector :=
                    Guikit.Command_Palette.Results (Palette);
                  Index   : constant Natural := Guikit.Command_Palette.Selected_Index (Palette);
               begin
                  if Index in 1 .. Natural (Results.Length) then
                     declare
                        Ignored : constant Archive.UI.Dispatch_Result :=
                          Execute_Palette_Command (Runtime, To_String (Results.Element (Index).Identifier));
                     begin
                        null;
                     end;
                  end if;
               end;
            end if;
         end;
         return;
      end if;

      --  The search field takes the keyboard when clicked and gives it up
      --  to a click anywhere else; the filter typed stays.
      declare
         Box_X, Box_Y, Box_W, Box_H : Natural;
      begin
         Archive.GUI_Frame.Search_Box (Shell, Runtime.Config.Width, Box_X, Box_Y, Box_W, Box_H);
         Runtime.Filter_Editing :=
           Box_W > 0 and then X >= Box_X and then X < Box_X + Box_W
           and then Y >= Box_Y and then Y < Box_Y + Box_H;
         if Runtime.Filter_Editing then
            Runtime.Filter_Cursor := Archive.Model.Filter_Text (Runtime.App_Model)'Length;
            return;
         end if;
      end;

      --  An entry in the content area.
      if X >= 0 and then Y >= 0 then
         declare
            Index : constant Natural :=
              Guikit.Item_Grid.Item_At (Archive.GUI_Frame.Content_Cells (Shell), Natural (X), Natural (Y));
         begin
            if Index in 1 .. Natural (Shell.Content_Rows.Length) then
               declare
                  Id : constant Archive.Types.Entry_Id := Shell.Content_Rows.Element (Index).Entry_Id;
               begin
                  Archive.Model.Set_Focus (Runtime.App_Model, Archive.Model.Content_Focus);
                  Archive.Model.Set_Focused_Entry (Runtime.App_Model, Id);
                  if Modifiers (Guikit.Input.Control_Key) then
                     Archive.Model.Toggle_Selection (Runtime.App_Model, Id);
                  else
                     Archive.Model.Select_Only (Runtime.App_Model, Id);
                  end if;
                  if Double then
                     Archive.Model.Activate_Focused_Entry (Runtime.App_Model);
                  end if;
               end;
               return;
            end if;
         end;
      end if;

      --  A folder of the path bar shows that directory.
      for Crumb of Archive.GUI_Frame.Path_Crumbs (Shell, Runtime.Config.Width) loop
         if X >= Crumb.X and then X < Crumb.X + Crumb.Width
           and then Y >= Crumb.Y and then Y < Crumb.Y + Crumb.Height
         then
            Archive.Model.Set_Current_Directory (Runtime.App_Model, Crumb.Directory);
            return;
         end if;
      end loop;

      --  A cell of the view switcher shows that view.
      declare
         View : constant Archive.Commands.Command_Id := Archive.GUI_Frame.View_Command_At (Shell, X, Y);
      begin
         if View /= Archive.Commands.No_Command then
            declare
               Ignored : constant Archive.UI.Dispatch_Result :=
                 Dispatch_Command (Runtime, View, Archive.UI.Toolbar_Source);
            begin
               null;
            end;
            return;
         end if;
      end;

      for Button of Archive.GUI_Frame.Toolbar_Buttons (Shell, Runtime.Config.Width) loop
         if X >= Button.X and then X < Button.X + Button.Width
           and then Y >= Button.Y and then Y < Button.Y + Button.Height
         then
            if Button.More then
               Archive.Model.Set_Toolbar_Overflow_Open (Runtime.App_Model, True);
            elsif Button.Enabled then
               declare
                  Ignored : constant Archive.UI.Dispatch_Result :=
                    Dispatch_Command (Runtime, Button.Command, Archive.UI.Toolbar_Source);
               begin
                  null;
               end;
            end if;
            return;
         end if;
      end loop;
   end Clicked;

   procedure Accessibility_Request
     (Runtime  : in out Runtime_State;
      Item     : A11y.Hosts.Request;
      Nodes    : Guikit.Draw.Accessibility_Node_Vectors.Vector;
      Mirrored : Boolean := False)
   is
      use type A11y.Hosts.Request_Kind;
      use type Guikit.Draw.Accessibility_Role;
      Shown_X : constant Natural := Guikit.Accessibility.Centre_X (Item);
      --  The frame is laid out left to right and mirrored only when shown.
      X       : constant Natural :=
        (if Mirrored and then Shown_X <= Runtime.Config.Width
         then Guikit.Mirroring.Mirror_X (Shown_X, Runtime.Config.Width) else Shown_X);
      Entry_Node : constant Boolean :=
        Item.Node in Nodes.First_Index .. Nodes.Last_Index
        and then Nodes (Item.Node).Role = Guikit.Draw.Role_List_Item;
   begin
      Clicked
        (Runtime, X, Guikit.Accessibility.Centre_Y (Item),
         Double => Item.Kind = A11y.Hosts.Activate_Request and then Entry_Node);
   end Accessibility_Request;

   procedure Request_Close (Runtime : in out Runtime_State) is
   begin
      Archive.Model.Request_Quit (Runtime.App_Model);
   end Request_Close;

   function Runtime_Report (Runtime : Runtime_State) return String is
      Shell      : constant Archive.UI.Shell_Snapshot := Snapshot (Runtime);
      Validation : constant Validation_Result := Validate (Runtime);
      Frame      : constant Archive.GUI_Frame.Frame := Render_Frame (Runtime);
      Frame_Check : constant Archive.GUI_Frame.Frame_Validation := Archive.GUI_Frame.Validate (Frame);
   begin
      return "archive gui runtime: ready=" & Boolean'Image (Validation.Ready)
        & " reason=" & To_String (Validation.Reason_Key)
        & " title=" & To_String (Shell.Title)
        & " open_status=" & Archive.Operations.Opening.Operation_Status'Image
          (Open_Operation_Status (Runtime))
        & " source=" & To_String (Shell.Source.Path)
        & " recent=" & Natural'Image (Shell.Settings.Recent_Count)
        & " menus=" & Natural'Image (Natural (Shell.Menus.Sections.Length))
        & " toolbar=" & Natural'Image (Natural (Shell.Toolbar.Commands.Length))
        & " status=" & To_String (Shell.Status_Text)
        --  The first listed entry as the view writes it, in the user's
        --  locale: its name, kind, size and modified time.
        & (if Shell.Content_Rows.Is_Empty then ""
           else " first_entry=" & To_String (Shell.Content_Rows.First_Element.Name)
                & "|" & To_String (Shell.Content_Rows.First_Element.Kind_Text)
                & "|" & To_String (Shell.Content_Rows.First_Element.Size_Text)
                & "|" & To_String (Shell.Content_Rows.First_Element.Modified_Text))
        & " backend=" & Archive.Localization.Text ("runtime.backend.headless", To_String (Runtime.Config.Locale))
        & " rectangles=" & Natural'Image (Frame_Check.Rectangle_Count)
        & " text=" & Natural'Image (Frame_Check.Text_Count)
        & " accessibility=" & Natural'Image (Frame_Check.Accessibility_Count)
        & " vertices=" & Natural'Image (Frame_Check.Vertex_Count);
   end Runtime_Report;
end Archive.GUI_Runtime;
