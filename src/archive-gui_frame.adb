with Ada.Containers.Indefinite_Vectors;
with Ada.Strings.Unbounded;

with Guikit.File_Icons;
with Guikit.Layout;
with Guikit.List_Panel;
with Guikit.Mirroring;
with Guikit.Segmented;
with Guikit.Text_Fields;
with Guikit.Text_Preview;
with Guikit.Widgets;

with Archive.Archives.Entries;
with Archive.Folding;
with Archive.Fonts;
with Archive.Model;
with Archive.Preview;
with Archive.Settings;
with Archive.View_Snapshots.Breadcrumbs;
with Archive.View_Snapshots.Command_Surfaces;

package body Archive.GUI_Frame is
   use Ada.Strings.Unbounded;

   Toolbar_Button_Padding : constant Natural := 8;

   --  The toolbar is files': square buttons that show a picture, a gap after
   --  the three that navigate, and the path bar in the room that is left.
   Toolbar_Start  : constant Natural := 6;
   Toolbar_Gap    : constant Natural := 2;
   Group_Gap      : constant Natural := 10;
   Path_Gap       : constant Natural := 8;
   Path_Min_Width : constant Natural := 220;
   Search_Width   : constant Natural := 180;
   --  What stands after the buttons at the least: the path bar, a gap and
   --  the search field.
   Tail_Min_Width : constant Natural := Path_Min_Width + Path_Gap + Search_Width;
   Navigation_Count : constant := 3;

   function Text_Width (Text : Archive.Types.UString) return Natural is
     (Guikit.Layout.Label_Pixel_Width
        (To_String (Text), Guikit.Layout.Caret_Advance_Width (Archive.UI.Default_Line_Height)));

   function Button_Width (Label : Archive.Types.UString) return Natural is
     (Guikit.Layout.Label_Pixel_Width
        (To_String (Label), Guikit.Layout.Caret_Advance_Width (Archive.UI.Default_Line_Height))
      + 2 * Toolbar_Button_Padding);

   --  A toolbar button's side and top edge: the bar's height less a margin.
   function Button_Side (Shell : Archive.UI.Shell_Snapshot) return Natural is
     (if Shell.Layout.Toolbar_H > 8 then Shell.Layout.Toolbar_H - 8 else Shell.Layout.Toolbar_H);

   function Button_Top (Shell : Archive.UI.Shell_Snapshot) return Natural is
     ((Shell.Layout.Toolbar_H - Button_Side (Shell)) / 2);

   --  A command as the menus list it: its name, and whether it is enabled.
   function Command_Row
     (Shell : Archive.UI.Shell_Snapshot;
      Id    : Archive.Commands.Command_Id)
      return Archive.View_Snapshots.Command_Surfaces.Surface_Command
   is
      use type Archive.Commands.Command_Id;
   begin
      for Section of Shell.Menus.Sections loop
         for Command of Section.Commands loop
            if Command.Id = Id then
               return Command;
            end if;
         end loop;
      end loop;
      return (Id => Id, others => <>);
   end Command_Row;

   --  The toolbar's commands in the order shown: back, forward and up, then
   --  the toolbar snapshot's.
   function Bar_Commands
     (Shell : Archive.UI.Shell_Snapshot)
      return Archive.View_Snapshots.Command_Surfaces.Surface_Command_Vectors.Vector
   is
      Result : Archive.View_Snapshots.Command_Surfaces.Surface_Command_Vectors.Vector;
   begin
      Result.Append (Command_Row (Shell, Archive.Commands.Navigate_Back_Command));
      Result.Append (Command_Row (Shell, Archive.Commands.Navigate_Forward_Command));
      Result.Append (Command_Row (Shell, Archive.Commands.Navigate_Parent_Command));
      for Command of Shell.Toolbar.Commands loop
         Result.Append (Command);
      end loop;
      return Result;
   end Bar_Commands;

   function Glyph_Of (Id : Archive.Commands.Command_Id) return Guikit.Glyph_Icons.Glyph_Kind is
     (case Id is
         when Archive.Commands.Navigate_Back_Command    => Guikit.Glyph_Icons.Back,
         when Archive.Commands.Navigate_Forward_Command => Guikit.Glyph_Icons.Forward,
         when Archive.Commands.Navigate_Parent_Command  => Guikit.Glyph_Icons.Parent,
         when Archive.Commands.Open_Archive_Command     => Guikit.Glyph_Icons.Open,
         when Archive.Commands.New_Archive_Command      => Guikit.Glyph_Icons.New_Document,
         when Archive.Commands.Reload_Archive_Command   => Guikit.Glyph_Icons.Reload,
         when Archive.Commands.Add_Files_Command        => Guikit.Glyph_Icons.Create,
         when Archive.Commands.Remove_Selected_Command  => Guikit.Glyph_Icons.Delete,
         when Archive.Commands.Save_Archive_Command     => Guikit.Glyph_Icons.Save,
         when Archive.Commands.Extract_Selected_Command
            | Archive.Commands.Extract_All_Command      => Guikit.Glyph_Icons.Extract,
         when Archive.Commands.Verify_Archive_Command   => Guikit.Glyph_Icons.Verify,
         when Archive.Commands.Toggle_Preview_Command   => Guikit.Glyph_Icons.Side_Panel,
         when others                                    => Guikit.Glyph_Icons.Menu);

   --  The left edge of the button after Count buttons.
   function Button_Left (Shell : Archive.UI.Shell_Snapshot; Count : Natural) return Natural is
     (Toolbar_Start + Count * (Button_Side (Shell) + Toolbar_Gap)
      + (if Count >= Navigation_Count then Group_Gap else 0));

   --  How many of the toolbar's commands are shown as buttons: all of them
   --  when the path bar keeps its least width beside them, otherwise as many
   --  as leave room for it and for the button that opens the rest.
   function Shown_Commands
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Natural
   is
      Count : constant Natural := Natural (Bar_Commands (Shell).Length);
      Fits  : Natural := Count;
   begin
      if Button_Left (Shell, Count) + Path_Gap + Tail_Min_Width <= Width then
         return Count;
      end if;
      --  Fits + 1: the button that opens the rest takes a place too.
      while Fits > 0 and then Button_Left (Shell, Fits + 1) + Path_Gap + Tail_Min_Width > Width loop
         Fits := Fits - 1;
      end loop;
      return Fits;
   end Shown_Commands;

   function Toolbar_Buttons
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Toolbar_Button_Vectors.Vector
   is
      Commands : constant Archive.View_Snapshots.Command_Surfaces.Surface_Command_Vectors.Vector :=
        Bar_Commands (Shell);
      Shown    : constant Natural := Shown_Commands (Shell, Width);
      Side     : constant Natural := Button_Side (Shell);
      Top      : constant Natural := Button_Top (Shell);
      Result   : Toolbar_Button_Vectors.Vector;
   begin
      for Index in 1 .. Shown loop
         declare
            Command : constant Archive.View_Snapshots.Command_Surfaces.Surface_Command :=
              Commands.Element (Index);
         begin
            Result.Append
              (Toolbar_Button'(X => Button_Left (Shell, Index - 1), Y => Top, Width => Side, Height => Side,
                               Command => Command.Id, Enabled => Command.Enabled, Label => Command.Name,
                               Shortcut => Command.Shortcut,
                               More => False, Glyph => Glyph_Of (Command.Id)));
         end;
      end loop;
      if Shown < Natural (Commands.Length) then
         Result.Append
           (Toolbar_Button'(X => Button_Left (Shell, Shown), Y => Top, Width => Side, Height => Side,
                            Command => Archive.Commands.No_Command, Enabled => True,
                            Label => Shell.Toolbar_More_Label, Shortcut => Null_Unbounded_String,
                            More => True, Glyph => Guikit.Glyph_Icons.Menu));
      end if;
      return Result;
   end Toolbar_Buttons;

   procedure Search_Box
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural;
      X, Y, W, H : out Natural)
   is
      Buttons : constant Toolbar_Button_Vectors.Vector := Toolbar_Buttons (Shell, Width);
      Left    : constant Natural :=
        (if Buttons.Is_Empty then Toolbar_Start
         else Buttons.Last_Element.X + Buttons.Last_Element.Width + Path_Gap);
      Shown   : constant Boolean :=
        Shell.Layout.Toolbar_H > 0 and then Width >= Left + Search_Width + Toolbar_Start;
   begin
      X := (if Shown then Width - Toolbar_Start - Search_Width else 0);
      Y := Button_Top (Shell);
      W := (if Shown then Search_Width else 0);
      H := Button_Side (Shell);
   end Search_Box;

   --  The path bar's box: from after the last button to the search field.
   procedure Path_Bar_Box
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural;
      X, Y, W, H : out Natural)
   is
      Buttons : constant Toolbar_Button_Vectors.Vector := Toolbar_Buttons (Shell, Width);
      Left    : constant Natural :=
        (if Buttons.Is_Empty then Toolbar_Start
         else Buttons.Last_Element.X + Buttons.Last_Element.Width + Path_Gap);
   begin
      X := Left;
      Y := Button_Top (Shell);
      W := (if Width > Left + Toolbar_Start then Width - Left - Toolbar_Start else 0);
      H := Button_Side (Shell);
      declare
         Search_X, Search_Y, Search_W, Search_H : Natural;
      begin
         Search_Box (Shell, Width, Search_X, Search_Y, Search_W, Search_H);
         if Search_W > 0 then
            W := (if Search_X > Left + Path_Gap then Search_X - Path_Gap - Left else 0);
         end if;
      end;
   end Path_Bar_Box;

   function Path_Crumbs
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Path_Crumb_Vectors.Vector
   is
      Cell_W  : constant Positive := Guikit.Layout.Caret_Advance_Width (Archive.UI.Default_Line_Height);
      Chevron : constant Natural := 3 * Cell_W;
      Result  : Path_Crumb_Vectors.Vector;
      X, Y, W, H : Natural;
      First   : Positive := 1;
      Needed  : Natural := 0;
   begin
      Path_Bar_Box (Shell, Width, X, Y, W, H);
      if not Shell.Breadcrumb.Valid or else Shell.Breadcrumb.Items.Is_Empty or else W <= 2 * Cell_W then
         return Result;
      end if;

      --  The folders that fit, counted from the one shown backwards: the
      --  leading ones are left out, never the directory itself.
      First := Shell.Breadcrumb.Items.Last_Index + 1;
      for Index in reverse Shell.Breadcrumb.Items.First_Index .. Shell.Breadcrumb.Items.Last_Index loop
         declare
            Item_W : constant Natural :=
              Guikit.Layout.Label_Pixel_Width (To_String (Shell.Breadcrumb.Items.Element (Index).Name), Cell_W)
              + Chevron;
         begin
            exit when Needed + Item_W + 2 * Cell_W > W and then First <= Shell.Breadcrumb.Items.Last_Index;
            Needed := Needed + Item_W;
            First := Index;
         end;
      end loop;

      declare
         Left : Natural := X + Cell_W;
      begin
         for Index in First .. Shell.Breadcrumb.Items.Last_Index loop
            declare
               Item   : constant Archive.View_Snapshots.Breadcrumbs.Breadcrumb_Item :=
                 Shell.Breadcrumb.Items.Element (Index);
               Name_W : constant Natural :=
                 Natural'Min
                   (Guikit.Layout.Label_Pixel_Width (To_String (Item.Name), Cell_W),
                    (if X + W > Left + Cell_W then X + W - Left - Cell_W else 0));
            begin
               exit when Name_W = 0;
               Result.Append
                 (Path_Crumb'(X => Left, Y => Y, Width => Name_W, Height => H,
                              Directory => Item.Entry_Id, Name => Item.Name));
               Left := Left + Name_W + Chevron;
            end;
         end loop;
      end;
      return Result;
   end Path_Crumbs;

   --  The view switcher: three pictured cells at the bottom bar's left, in
   --  files' order (rows, icons, details).
   View_Commands : constant array (1 .. 3) of Archive.Commands.Command_Id :=
     [Archive.Commands.Select_Compact_View_Command,
      Archive.Commands.Select_Grid_View_Command,
      Archive.Commands.Select_Details_View_Command];

   function View_Segments (Shell : Archive.UI.Shell_Snapshot) return Guikit.Segmented.Segment_Vectors.Vector is
      Result : Guikit.Segmented.Segment_Vectors.Vector;
   begin
      for Id of View_Commands loop
         declare
            Row : constant Archive.View_Snapshots.Command_Surfaces.Surface_Command := Command_Row (Shell, Id);
         begin
            Result.Append
              (Guikit.Segmented.Segment'
                 (Label => Row.Name, Tooltip => Row.Name, Enabled => Row.Enabled, Pictured => True));
         end;
      end loop;
      return Result;
   end View_Segments;

   function View_Switcher_Width (Shell : Archive.UI.Shell_Snapshot) return Natural is
     (Guikit.Segmented.Natural_Width (View_Segments (Shell), Archive.UI.Default_Line_Height));

   function View_Command_At
     (Shell : Archive.UI.Shell_Snapshot;
      X, Y  : Integer)
      return Archive.Commands.Command_Id
   is
      Segments : constant Guikit.Segmented.Segment_Vectors.Vector := View_Segments (Shell);
      Cell     : Natural := 0;
   begin
      if Y < Shell.Layout.Status_Y or else Y >= Shell.Layout.Status_Y + Shell.Layout.Status_H then
         return Archive.Commands.No_Command;
      end if;
      Cell := Guikit.Segmented.Cell_At
        (Segments, 0, View_Switcher_Width (Shell), Archive.UI.Default_Line_Height, X);
      if Cell in View_Commands'Range and then Segments.Element (Cell).Enabled then
         return View_Commands (Cell);
      end if;
      return Archive.Commands.No_Command;
   end View_Command_At;

   function Toolbar_Overflow_Rows
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Toolbar_Button_Vectors.Vector
   is
      Shown   : constant Natural := Shown_Commands (Shell, Width);
      Buttons : constant Toolbar_Button_Vectors.Vector := Toolbar_Buttons (Shell, Width);
      Commands : constant Archive.View_Snapshots.Command_Surfaces.Surface_Command_Vectors.Vector :=
        Bar_Commands (Shell);
      Result  : Toolbar_Button_Vectors.Vector;
      Menu_W  : Natural := 0;
      Keys_W  : Natural := 0;
      Row_H   : constant Natural := Archive.UI.Default_Line_Height + 8;
   begin
      if Buttons.Is_Empty or else not Buttons.Last_Element.More then
         return Result;
      end if;
      for Index in Shown + 1 .. Natural (Commands.Length) loop
         Menu_W := Natural'Max (Menu_W, Button_Width (Commands.Element (Index).Name));
         Keys_W := Natural'Max (Keys_W, Text_Width (Commands.Element (Index).Shortcut));
      end loop;
      --  Room for the widest shortcut after the longest name, two cells clear.
      if Keys_W > 0 then
         Menu_W := Menu_W + Keys_W + 2 * Guikit.Layout.Caret_Advance_Width (Archive.UI.Default_Line_Height);
      end if;
      declare
         More   : constant Toolbar_Button := Buttons.Last_Element;
         --  Under the More button, kept inside the window.
         Left   : constant Natural :=
           (if More.X + Menu_W > Width and then Width > Menu_W then Width - Menu_W else More.X);
         Y      : Natural := More.Y + More.Height + 2;
      begin
         for Index in Shown + 1 .. Natural (Commands.Length) loop
            declare
               Command : constant Archive.View_Snapshots.Command_Surfaces.Surface_Command :=
                 Commands.Element (Index);
            begin
               Result.Append
                 (Toolbar_Button'(X => Left, Y => Y, Width => Menu_W, Height => Row_H,
                                  Command => Command.Id, Enabled => Command.Enabled, Label => Command.Name,
                                  Shortcut => Command.Shortcut,
                                  More => False, Glyph => Glyph_Of (Command.Id)));
               Y := Y + Row_H;
            end;
         end loop;
      end;
      return Result;
   end Toolbar_Overflow_Rows;
   use type Archive.Archives.Entries.Entry_Kind;
   use type Archive.Model.Focus_Region;
   use type Archive.Model.Overlay_Kind;
   use type Guikit.Item_Grid.View_Kind;

   procedure Add_Text
     (Commands : in out Guikit.Draw.Text_Command_Vectors.Vector;
      X        : Natural;
      Y        : Natural;
      Width    : Natural;
      Height   : Natural;
      Value    : Archive.Types.UString;
      Color    : Guikit.Draw.Render_Color := Guikit.Draw.Text_Color)
   is
   begin
      if Width > 0 and then Height > 0 and then Length (Value) > 0 then
         Commands.Append
           (Guikit.Draw.Text_Command'
              (X            => X,
               Y            => Y,
               Width        => Width,
               Height       => Height,
               Text         => Value,
               Color        => Color,
               Truncated    => False,
               Scale_To_Box => False,
               Align_End    => False,
               Italic       => False,
               Mirror_Glyph => False,
               Cut_Columns  => Guikit.Draw.Auto_Cut,
               Clip_Bottom  => 0));
      end if;
   end Add_Text;

   procedure Add_Accessibility
     (Nodes       : in out Guikit.Draw.Accessibility_Node_Vectors.Vector;
      Role        : Guikit.Draw.Accessibility_Role;
      X           : Natural;
      Y           : Natural;
      Width       : Natural;
      Height      : Natural;
      Name        : Archive.Types.UString;
      Description : Archive.Types.UString := Null_Unbounded_String;
      Focused     : Boolean := False;
      Selected    : Boolean := False;
      Enabled     : Boolean := True)
   is
   begin
      Nodes.Append
        (Guikit.Draw.Accessibility_Node'
           (Role        => Role,
            X           => X,
            Y           => Y,
            Width       => Width,
            Height      => Height,
            Name        => Name,
            Description => Description,
            Enabled     => Enabled,
            Selected    => Selected,
            Focused     => Focused));
   end Add_Accessibility;

   --  Whether the content area holds the keyboard: focused there, with no
   --  dialog or overlay in front of it. Only then is an entry (or the list)
   --  the screen reader's focus.
   function Content_Has_Keyboard (Shell : Archive.UI.Shell_Snapshot) return Boolean is
     (Shell.Focus.Region = Archive.Model.Content_Focus
      and then not Shell.Dialog.Visible
      and then not Shell.Overlay.Visible);

   function Grid_View (Mode : Archive.Types.View_Mode) return Guikit.Item_Grid.View_Kind is
   begin
      case Mode is
         when Archive.Types.Grid_View => return Guikit.Item_Grid.Icons_Large;
         when Archive.Types.Compact_View => return Guikit.Item_Grid.Icons_Small;
         when Archive.Types.Details_View => return Guikit.Item_Grid.Details;
      end case;
   end Grid_View;

   function Detail_Columns (X : Natural; W : Natural) return Guikit.Item_Grid.Detail_Column_Bounds is
      Result : Guikit.Item_Grid.Detail_Column_Bounds := [others => (X => 0, Width => 0)];
      Name_W : constant Natural := (if W > 360 then W / 3 else W / 2);
      Size_W : constant Natural := 96;
      Type_W : constant Natural := 140;
      Time_W : constant Natural := 180;
      Rest_X : constant Natural := X + Name_W;
   begin
      Result (Guikit.Item_Grid.Name_Column) := (X => X, Width => Name_W);
      if W > Name_W + Size_W then
         Result (Guikit.Item_Grid.Size_Column) := (X => Rest_X, Width => Size_W);
      end if;
      if W > Name_W + Size_W + Type_W then
         Result (Guikit.Item_Grid.Filetype_Column) := (X => Rest_X + Size_W, Width => Type_W);
      end if;
      if W > Name_W + Size_W + Type_W + Time_W then
         Result (Guikit.Item_Grid.Modified_Column) := (X => Rest_X + Size_W + Type_W, Width => Time_W);
      end if;
      return Result;
   end Detail_Columns;

   --  A tooltip naming what is under the pointer: under Anchor_Y, or above
   --  it for something at the window's bottom, kept inside the window.
   procedure Draw_Tip
     (Result   : in out Frame;
      W, H     : Natural;
      Label    : Archive.Types.UString;
      Anchor_X : Natural;
      Anchor_Y : Natural;
      Above    : Boolean)
   is
      Line_H : constant Positive := Archive.UI.Default_Line_Height;
      Box_W  : constant Natural := Natural'Min (Button_Width (Label), W);
      Box_H  : constant Natural := Line_H + 8;
      Box_X  : constant Natural := (if Anchor_X + Box_W > W then W - Box_W else Anchor_X);
      Box_Y  : constant Natural :=
        (if Above then (if Anchor_Y > Box_H + 4 then Anchor_Y - Box_H - 4 else 0)
         else Natural'Min (Anchor_Y + 4, (if H > Box_H then H - Box_H else 0)));
   begin
      if Length (Label) = 0 or else Box_W <= 2 * Toolbar_Button_Padding then
         return;
      end if;
      Guikit.Widgets.Draw_Tooltip
        (Result.Overlay_Rectangles, Result.Overlay_Text, W, H, Box_X, Box_Y, Box_W, Box_H,
         Guikit.Draw.Overlay_Color, Guikit.Draw.Border_Color,
         Box_X + Toolbar_Button_Padding, Box_Y + 4, Box_W - 2 * Toolbar_Button_Padding, Line_H,
         Label, False, Guikit.Draw.Text_Color);
   end Draw_Tip;

   --  The path bar, in the toolbar: a field holding the folders from the
   --  archive's root to the directory shown, a chevron between each two; the
   --  last, the directory itself, in the text colour and the ones above it
   --  muted. A folder under the pointer is lit, as a button is.
   procedure Draw_Path_Bar (Result : in out Frame; Shell : Archive.UI.Shell_Snapshot; W : Natural; H : Natural) is
      Line_H : constant Positive := Archive.UI.Default_Line_Height;
      Cell_W : constant Positive := Guikit.Layout.Caret_Advance_Width (Line_H);
      Crumbs : constant Path_Crumb_Vectors.Vector := Path_Crumbs (Shell, W);
      X, Y, Box_W, Box_H : Natural;

      --  A chevron pointing right, Cell_W wide, centred on (CX, CY).
      procedure Chevron (CX, CY : Float) is
         A : constant Float := Float (Cell_W) * 0.45;   --  half its height
         D : constant Float := Float (Cell_W) * 0.45;   --  its depth
         T : constant Float := Float'Max (1.5, Float (Line_H) / 14.0);
         procedure Tri (X1, Y1, X2, Y2, X3, Y3 : Float) is
         begin
            Result.Triangles.Append
              (Guikit.Draw.Triangle_Command'
                 (X1 => X1, Y1 => Y1, X2 => X2, Y2 => Y2, X3 => X3, Y3 => Y3,
                  Color => Guikit.Draw.Muted_Text_Color));
         end Tri;
      begin
         Tri (CX - D / 2.0, CY - A, CX - D / 2.0 + T, CY - A, CX + D / 2.0 + T, CY);
         Tri (CX - D / 2.0, CY - A, CX + D / 2.0 + T, CY, CX + D / 2.0, CY);
         Tri (CX - D / 2.0, CY + A, CX - D / 2.0 + T, CY + A, CX + D / 2.0 + T, CY);
         Tri (CX - D / 2.0, CY + A, CX + D / 2.0 + T, CY, CX + D / 2.0, CY);
      end Chevron;
   begin
      Path_Bar_Box (Shell, W, X, Y, Box_W, Box_H);
      if Box_W = 0 then
         return;
      end if;
      Guikit.Widgets.Draw_Input_Field
        (Result.Rectangles, W, H, X, Y, Box_W, Box_H, Guikit.Draw.Input_Color, Guikit.Draw.Border_Color);
      --  The bar's name is a screen reader's; an empty bar shows no text.
      Add_Accessibility
        (Result.Accessibility, Guikit.Draw.Role_Pane, X, Y, Box_W, Box_H, Shell.Breadcrumb_Label);
      for Index in Crumbs.First_Index .. Crumbs.Last_Index loop
         declare
            Crumb   : constant Path_Crumb := Crumbs.Element (Index);
            Last    : constant Boolean := Index = Crumbs.Last_Index;
            Hovered : constant Boolean :=
              Shell.Pointer_X >= Crumb.X and then Shell.Pointer_X < Crumb.X + Crumb.Width
              and then Shell.Pointer_Y >= Crumb.Y and then Shell.Pointer_Y < Crumb.Y + Crumb.Height;
            Text_Y  : constant Natural :=
              Crumb.Y + (if Crumb.Height > Line_H then (Crumb.Height - Line_H) / 2 else 0);
         begin
            if Hovered and then not Last and then Crumb.Height > 4 then
               Result.Rectangles.Append
                 (Guikit.Draw.Rectangle_Command'
                    (X => (if Crumb.X > Cell_W / 2 then Crumb.X - Cell_W / 2 else 0), Y => Crumb.Y + 2,
                     Width => Crumb.Width + Cell_W, Height => Crumb.Height - 4,
                     Color => Guikit.Draw.Hover_Color));
            end if;
            Add_Text (Result.Text, Crumb.X, Text_Y, Crumb.Width, Line_H, Crumb.Name,
                      (if Last then Guikit.Draw.Text_Color else Guikit.Draw.Muted_Text_Color));
            Add_Accessibility
              (Result.Accessibility, Guikit.Draw.Role_Button, Crumb.X, Crumb.Y, Crumb.Width, Crumb.Height,
               Crumb.Name);
            if not Last then
               Chevron
                 (Float (Crumb.X + Crumb.Width) + 1.5 * Float (Cell_W),
                  Float (Crumb.Y) + Float (Crumb.Height) / 2.0);
            end if;
         end;
      end loop;
   end Draw_Path_Bar;

   --  The search field: the filter typed, or its placeholder while empty,
   --  outlined and with a caret while it holds the keyboard.
   procedure Draw_Search_Field (Result : in out Frame; Shell : Archive.UI.Shell_Snapshot; W : Natural; H : Natural) is
      Line_H : constant Positive := Archive.UI.Default_Line_Height;
      Pad    : constant Natural := 6;
      X, Y, Box_W, Box_H : Natural;
   begin
      Search_Box (Shell, W, X, Y, Box_W, Box_H);
      if Box_W <= 2 * Pad then
         return;
      end if;
      declare
         Typed  : constant String := To_String (Shell.Filter_Text);
         Text_W : constant Natural := Box_W - 2 * Pad;
         Text_Y : constant Natural := Y + (if Box_H > Line_H then (Box_H - Line_H) / 2 else 0);
         Cursor : constant Natural := Natural'Min (Shell.Filter_Cursor, Typed'Length);
         View   : constant Guikit.Text_Fields.View :=
           Guikit.Text_Fields.View_Of (Typed, Cursor, Text_W, Line_H, Caret_Width => 2);
      begin
         Guikit.Widgets.Draw_Input_Field
           (Result.Rectangles, W, H, X, Y, Box_W, Box_H, Guikit.Draw.Input_Color,
            (if Shell.Filter_Editing then Guikit.Draw.Selection_Color else Guikit.Draw.Border_Color));
         if Typed = "" then
            if not Shell.Filter_Editing then
               Add_Text (Result.Text, X + Pad, Text_Y, Text_W, Line_H, Shell.Filter_Placeholder,
                         Guikit.Draw.Muted_Text_Color);
            end if;
         elsif Typed'Length > View.Skip_Bytes then
            Result.Text.Append
              (Guikit.Draw.Text_Command'
                 (X            => X + Pad,
                  Y            => Text_Y,
                  Width        => Text_W,
                  Height       => Line_H,
                  Text         => To_Unbounded_String (Typed (Typed'First + View.Skip_Bytes .. Typed'Last)),
                  Color        => Guikit.Draw.Text_Color,
                  Truncated    => False,
                  Scale_To_Box => False,
                  Align_End    => False,
                  Italic       => False,
                  Mirror_Glyph => False,
                  Cut_Columns  => View.Cut_Columns,
                  Clip_Bottom  => 0));
         end if;
         if Shell.Filter_Editing then
            Guikit.Widgets.Draw_Caret
              (Result.Rectangles, W, H, X + Pad + View.Caret_X, Text_Y, 2, Line_H, Guikit.Draw.Text_Color);
         end if;
         Add_Accessibility
           (Result.Accessibility, Guikit.Draw.Role_Text_Input, X, Y, Box_W, Box_H,
            (if Typed = "" then Shell.Filter_Placeholder else Shell.Filter_Text),
            Description => Shell.Filter_Placeholder, Focused => Shell.Filter_Editing);
      end;
   end Draw_Search_Field;

   --  The area the content's cells are laid out in: the content region less
   --  its margins and the gap above the first row.
   function Content_Area_W (Shell : Archive.UI.Shell_Snapshot) return Natural is
     (if Shell.Layout.Content_W > 16 then Shell.Layout.Content_W - 16 else 0);

   function Content_Area_H (Shell : Archive.UI.Shell_Snapshot) return Natural is
     (if Shell.Layout.Content_H > 8 then Shell.Layout.Content_H - 8 else 0);

   function Over_Content (Shell : Archive.UI.Shell_Snapshot; X, Y : Integer) return Boolean is
     (X >= 0
      and then X < Shell.Layout.Content_W
      and then Y >= Shell.Layout.Content_Y
      and then Y < Shell.Layout.Content_Y + Shell.Layout.Content_H);

   function Content_Row_Step (Shell : Archive.UI.Shell_Snapshot) return Positive is
     (Guikit.Item_Grid.Row_Step
        (Grid_View (Shell.Content_View.Mode), Content_Area_W (Shell), Archive.UI.Default_Line_Height));

   function Content_Max_Scroll (Shell : Archive.UI.Shell_Snapshot) return Natural is
     (Guikit.Item_Grid.Max_Scroll
        (Natural (Shell.Content_Rows.Length), Grid_View (Shell.Content_View.Mode),
         Content_Area_W (Shell), Content_Area_H (Shell), Archive.UI.Default_Line_Height));

   function Content_Scroll_Revealing
     (Shell    : Archive.UI.Shell_Snapshot;
      Position : Positive)
      return Natural is
     (Guikit.Item_Grid.Scroll_Revealing
        (Position, Grid_View (Shell.Content_View.Mode), Content_Area_W (Shell), Content_Area_H (Shell),
         Shell.Content_Scroll, Archive.UI.Default_Line_Height));

   function Content_Cells (Shell : Archive.UI.Shell_Snapshot) return Guikit.Item_Grid.Item_Layout_Vectors.Vector is
      Items   : Guikit.Item_Grid.Layout_Item_Vectors.Vector;
      View    : constant Guikit.Item_Grid.View_Kind := Grid_View (Shell.Content_View.Mode);
      --  The gap above the first row. The view's name used to stand here;
      --  the view itself says which it is.
      Header_H : constant Natural := 8;
      Content_Y : constant Natural := Shell.Layout.Content_Y + Header_H;
      Content_H : constant Natural :=
        (if Shell.Layout.Content_H > Header_H then Shell.Layout.Content_H - Header_H else 0);
   begin
      for I in 1 .. Natural (Shell.Content_Rows.Length) loop
         Items.Append
           (Guikit.Item_Grid.Layout_Item'
              (Visible_Index => I,
               Group_Header  => False,
               Label         => Shell.Content_Rows.Element (I).Name));
      end loop;

      return Guikit.Item_Grid.Calculate_Layout
        (Items         => Items,
         View          => View,
         Content_X     => 8,
         Content_Y     => Content_Y,
         Content_W     => (if Shell.Layout.Content_W > 16 then Shell.Layout.Content_W - 16 else 0),
         Content_H     => Content_H,
         Columns       => Detail_Columns (16, (if Shell.Layout.Content_W > 32 then Shell.Layout.Content_W - 32 else 0)),
         Scroll_Pixels => Shell.Content_Scroll,
         Line_Height   => Archive.UI.Default_Line_Height);
   end Content_Cells;

   procedure Draw_Content (Result : in out Frame; Shell : Archive.UI.Shell_Snapshot; W : Natural; H : Natural) is
      pragma Unreferenced (W);
      Layouts : constant Guikit.Item_Grid.Item_Layout_Vectors.Vector := Content_Cells (Shell);
      View    : constant Guikit.Item_Grid.View_Kind := Grid_View (Shell.Content_View.Mode);
      Tips    : Guikit.Draw.Tooltip_Command_Vectors.Vector;
   begin
      for Cell of Layouts loop
         if Cell.Height > 0 and then Cell.Visible_Index > 0 then
            declare
               Row : constant Archive.UI.Content_Row_Snapshot :=
                 Shell.Content_Rows.Element (Cell.Visible_Index);
               Background : constant Guikit.Item_Grid.Background_Kind :=
                 (if Row.Selected then Guikit.Item_Grid.Selected
                  elsif Row.Focused then Guikit.Item_Grid.Hovered
                  --  Alternate shading tells rows apart; over a grid of
                  --  icons it is only a checkerboard.
                  elsif View = Guikit.Item_Grid.Details and then Cell.Visible_Index mod 2 = 0
                  then Guikit.Item_Grid.Alternate
                  else Guikit.Item_Grid.No_Background);
            begin
               Guikit.Item_Grid.Draw_Item_Background
                 (Result.Rectangles, Shell.Layout.Content_W, H, Cell, Background,
                  Guikit.Draw.Selection_Color, Guikit.Draw.Hovered_Item_Color,
                  Guikit.Draw.Selected_Item_Color, Guikit.Draw.Pane_Color,
                  --  A row of the details list has the stripe; an icon's block has not.
                  Selection_Stripe => View = Guikit.Item_Grid.Details);
               if Cell.Icon_Size > 0 then
                  --  The icon of its kind, as files draws one: a folder, or
                  --  a page with the sign its name's extension gives it.
                  Guikit.File_Icons.Draw
                    (Result.Rectangles, Result.Triangles, Shell.Layout.Content_W, H,
                     Guikit.File_Icons.Kind_Of_Name
                       (To_String (Row.Name), Is_Directory => Row.Kind = Archive.Archives.Entries.Directory),
                     Cell.Icon_X, Cell.Icon_Y, Cell.Icon_Size,
                     Behind => Guikit.Draw.Main_Color);
               end if;
               Guikit.Item_Grid.Draw_Name_Field
                 (Result.Rectangles, Result.Text, Shell.Layout.Content_W, H, Cell, View,
                  False, Row.Focused, Row.Synthetic, Row.Name, 0, 20,
                  Guikit.Draw.Text_Color, Guikit.Draw.Muted_Text_Color,
                  Guikit.Draw.Border_Color, Guikit.Draw.Selection_Color,
                  Guikit.Draw.Text_Color);
               if View = Guikit.Item_Grid.Details then
                  Guikit.Item_Grid.Draw_Details_Row
                    (Result.Rectangles, Result.Text, Tips, Shell.Layout.Content_W, H, Cell, 20,
                     Row.Modified_Text, Row.Size_Text, Row.Kind_Text,
                     Row.Method_Text, Row.Path_Text, Row.Modified_Tooltip,
                     To_Unbounded_String (""), Row.Synthetic, Guikit.Draw.Text_Color,
                     Guikit.Draw.Muted_Text_Color, Guikit.Draw.Border_Color);
               end if;
               --  Named as the entry, described with its kind and size in
               --  the catalogue's words (Archive.UI.Build_Content_Rows).
               Add_Accessibility
                 (Result.Accessibility, Guikit.Draw.Role_List_Item, Cell.X, Cell.Y,
                  Cell.Width, Cell.Height,
                  (if Length (Row.Accessible_Name) > 0 then Row.Accessible_Name else Row.Name),
                  (if Length (Row.Accessible_Description) > 0 then Row.Accessible_Description
                   else Row.Kind_Text),
                  Row.Focused and then Content_Has_Keyboard (Shell), Row.Selected);
            end;
         end if;
      end loop;

      --  More rows than fit: a thumb at the side says where in them this is.
      declare
         Most  : constant Natural := Content_Max_Scroll (Shell);
         Track : constant Natural := Content_Area_H (Shell);
         Thumb : constant Guikit.Layout.Scrollbar_Thumb :=
           Guikit.Layout.Calculate_Scrollbar_Thumb
             (Track_Length    => Track,
              Visible_Amount  => Track,
              Total_Amount    => Track + Most,
              Scroll_Position => Natural'Min (Shell.Content_Scroll, Most),
              Max_Scroll      => Most,
              Min_Length      => Archive.UI.Default_Line_Height);
      begin
         if Most > 0 and then Thumb.Length > 0 and then Shell.Layout.Content_W > 6 then
            Result.Rectangles.Append
              (Guikit.Draw.Rectangle_Command'
                 (X      => Shell.Layout.Content_W - 6,
                  Y      => Shell.Layout.Content_Y + 8 + Thumb.Offset,
                  Width  => 4,
                  Height => Natural'Min (Thumb.Length, H - Natural'Min (H, Shell.Layout.Content_Y + 8 + Thumb.Offset)),
                  Color  => Guikit.Draw.Accent_Gray_Color));
         end if;
      end;
   end Draw_Content;

   function Command_Palette_For (Shell : Archive.UI.Shell_Snapshot) return Guikit.Command_Palette.Palette is
      Palette  : Guikit.Command_Palette.Palette;
      Commands : Guikit.Command_Palette.Command_Vectors.Vector;
   begin
      for Row of Shell.Command_Palette.Rows loop
         Commands.Append
           (Guikit.Command_Palette.Command'
              (Id          => Archive.Commands.Command_Id'Pos (Row.Id),
               Identifier  => Row.Identifier,
               Label       => Row.Name,
               Description => Row.Description,
               Shortcut    => Row.Shortcut,
               Enabled     => Row.Enabled,
               Icon        => Guikit.Command_Palette.No_Icon));
      end loop;

      Guikit.Command_Palette.Set_Configuration
        (Palette,
         (Line_Height    => Archive.UI.Default_Line_Height,
          Filter         => <>,
          Show_Icons     => False,
          Show_Shortcuts => True,
          Overlay        => True,
          Wrap_Selection => True,
          Placeholder    => Shell.Command_Palette_Label,
          Empty_State    => Shell.Command_Palette_Empty,
          Title          => Shell.Command_Palette_Label,
          Close_Label    => Shell.Close_Label));
      --  The query matches as files' does: full case folding over NFC.
      Guikit.Command_Palette.Set_Folding (Palette, Archive.Folding.Fold);
      Guikit.Command_Palette.Set_Commands (Palette, Commands);
      Guikit.Command_Palette.Set_Query (Palette, To_String (Shell.Command_Palette_Filter));
      Guikit.Command_Palette.Select_First (Palette);
      Guikit.Command_Palette.Move_Selection (Palette, Shell.Command_Palette_Moves);
      return Palette;
   end Command_Palette_For;

   procedure Command_Palette_Box
     (Width, Height : Natural;
      X, Y, W, H    : out Natural) is
   begin
      X := Width / 5;
      Y := Height / 5;
      W := (Width * 3) / 5;
      H := (Height * 3) / 5;
   end Command_Palette_Box;

   procedure Draw_Command_Palette
     (Result : in out Frame;
      Shell  : Archive.UI.Shell_Snapshot;
      W      : Natural;
      H      : Natural)
   is
      Palette : Guikit.Command_Palette.Palette := Command_Palette_For (Shell);
      Rects : Guikit.Draw.Rectangle_Command_Vectors.Vector;
      Text  : Guikit.Draw.Text_Command_Vectors.Vector;
      Icons : Guikit.Draw.Icon_Command_Vectors.Vector;
      Nodes : Guikit.Draw.Accessibility_Node_Vectors.Vector;
      Box_X, Box_Y, Box_W, Box_H : Natural;
   begin
      Command_Palette_Box (W, H, Box_X, Box_Y, Box_W, Box_H);
      Guikit.Command_Palette.Build_Frame
        (Palette, Box_X, Box_Y, Box_W, Box_H, W, H,
         Shell.Focus.Region = Archive.Model.Command_Palette_Focus, -1, -1,
         Rects, Text, Icons, Nodes);
      for Rect of Rects loop
         Result.Overlay_Rectangles.Append (Rect);
      end loop;
      for Line of Text loop
         Result.Overlay_Text.Append (Line);
      end loop;
      for Icon of Icons loop
         Result.Icons.Append (Icon);
      end loop;
      for Node of Nodes loop
         Result.Accessibility.Append (Node);
      end loop;
   end Draw_Command_Palette;

   procedure Append_Panel_Output
     (Result : in out Frame;
      Rects  : Guikit.Draw.Rectangle_Command_Vectors.Vector;
      Text   : Guikit.Draw.Text_Command_Vectors.Vector;
      Nodes  : Guikit.Draw.Accessibility_Node_Vectors.Vector)
   is
   begin
      for Rect of Rects loop
         Result.Overlay_Rectangles.Append (Rect);
      end loop;
      for Line of Text loop
         Result.Overlay_Text.Append (Line);
      end loop;
      for Node of Nodes loop
         Result.Accessibility.Append (Node);
      end loop;
   end Append_Panel_Output;

   procedure Settings_Panel_Box
     (Width, Height : Natural;
      X, Y, W, H    : out Natural) is
   begin
      X := Width / 6;
      Y := Height / 8;
      W := (Width * 2) / 3;
      H := (Height * 3) / 4;
   end Settings_Panel_Box;

   function Settings_Panel_For (Shell : Archive.UI.Shell_Snapshot) return Guikit.Settings_Panel.Panel is
      Panel  : Guikit.Settings_Panel.Panel;
      Fields : Guikit.Settings_Panel.Field_Vectors.Vector;

      function Bool_Value (Value : Boolean) return Archive.Types.UString is
      begin
         return To_Unbounded_String ((if Value then "true" else "false"));
      end Bool_Value;

      procedure Add_Section (Label : Archive.Types.UString) is
      begin
         Fields.Append
           (Guikit.Settings_Panel.Field'
              (Key           => Label,
               Label         => Label,
               Kind          => Guikit.Settings_Panel.Section,
               Value         => To_Unbounded_String (""),
               Option_Values => <>,
               Option_Labels => <>,
               Min           => 0,
               Max           => 0,
               Enabled       => True,
               Display       => <>,
               Help          => To_Unbounded_String ("")));
      end Add_Section;

      procedure Add_Toggle
        (Key   : String;
         Label : Archive.Types.UString;
         Value : Boolean)
      is
      begin
         Fields.Append
           (Guikit.Settings_Panel.Field'
              (Key           => To_Unbounded_String (Key),
               Label         => Label,
               Kind          => Guikit.Settings_Panel.Toggle,
               Value         => Bool_Value (Value),
               Option_Values => <>,
               Option_Labels => <>,
               Min           => 0,
               Max           => 0,
               Enabled       => True,
               Display       => <>,
               Help          => To_Unbounded_String ("")));
      end Add_Toggle;

      procedure Add_View_Choice is
         Values : Guikit.Settings_Panel.UString_Vectors.Vector;
         Labels : Guikit.Settings_Panel.UString_Vectors.Vector;
      begin
         Values.Append (To_Unbounded_String ("grid"));
         Values.Append (To_Unbounded_String ("compact"));
         Values.Append (To_Unbounded_String ("details"));
         Labels.Append (Shell.Settings.Grid_Label);
         Labels.Append (Shell.Settings.Compact_Label);
         Labels.Append (Shell.Settings.Details_Label);
         Fields.Append
           (Guikit.Settings_Panel.Field'
              (Key           => To_Unbounded_String ("default_view"),
               Label         => Shell.Settings.View_Label,
               Kind          => Guikit.Settings_Panel.Choice,
               Value         => To_Unbounded_String
                 (Archive.Settings.View_Mode_Token (Shell.Settings.Default_View)),
               Option_Values => Values,
               Option_Labels => Labels,
               Min           => 0,
               Max           => 0,
               Enabled       => True,
               Display       => <>,
               Help          => To_Unbounded_String ("")));
      end Add_View_Choice;

      --  The font: automatic, or an installed monospaced family (the rows are
      --  laid out in fixed cells); a chosen font no longer listed stays a
      --  choice, by its file name. It applies at once, so stepping through
      --  the fonts shows each.
      procedure Add_Font_Choice is
         Values : Guikit.Settings_Panel.UString_Vectors.Vector;
         Labels : Guikit.Settings_Panel.UString_Vectors.Vector;
         Listed : Boolean := Length (Shell.Settings.Font_Path) = 0;

         function File_Name (Path : String) return String is
         begin
            for Index in reverse Path'Range loop
               if Path (Index) in '/' | '\' then
                  return Path (Index + 1 .. Path'Last);
               end if;
            end loop;
            return Path;
         end File_Name;
      begin
         Values.Append (To_Unbounded_String (""));
         Labels.Append (Shell.Settings.Font_Automatic_Label);
         for Family of Archive.Fonts.Monospace_Families loop
            Values.Append (Family.Path);
            Labels.Append (Family.Name);
            Listed := Listed or else Family.Path = Shell.Settings.Font_Path;
         end loop;
         if not Listed then
            Values.Append (Shell.Settings.Font_Path);
            Labels.Append (To_Unbounded_String (File_Name (To_String (Shell.Settings.Font_Path))));
         end if;
         Fields.Append
           (Guikit.Settings_Panel.Field'
              (Key           => To_Unbounded_String ("font"),
               Label         => Shell.Settings.Font_Label,
               Kind          => Guikit.Settings_Panel.Choice,
               Value         => Shell.Settings.Font_Path,
               Option_Values => Values,
               Option_Labels => Labels,
               Min           => 0,
               Max           => 0,
               Enabled       => True,
               Display       => <>,
               Help          => To_Unbounded_String ("")));
      end Add_Font_Choice;
   begin
      Add_Section (Shell.Settings.General_Section_Label);
      Add_View_Choice;
      Add_Toggle
        ("directories_first", Shell.Settings.Directories_First_Label,
         Shell.Settings.Directories_First);
      Add_Toggle
        ("preview_visible", Shell.Settings.Preview_Visible_Label,
         Shell.Settings.Preview_Visible);
      Add_Section (Shell.Settings.Layout_Section_Label);
      Add_Toggle
        ("toolbar_visible", Shell.Settings.Toolbar_Visible_Label,
         Shell.Settings.Toolbar_Visible);
      Add_Toggle
        ("status_bar_visible", Shell.Settings.Status_Bar_Visible_Label,
         Shell.Settings.Status_Bar_Visible);
      Add_Font_Choice;

      Guikit.Settings_Panel.Set_Configuration
        (Panel,
         (Line_Height     => Archive.UI.Default_Line_Height,
          Title           => Shell.Settings.Title,
          Status          => Shell.Settings.Status_Text,
          Status_Is_Error => False,
          Switch_Tooltip  => To_Unbounded_String (""),
          Close_Label     => Shell.Close_Label,
          Bare            => False));
      Guikit.Settings_Panel.Set_Fields (Panel, Fields);
      --  Back to where the keyboard left the panel: its section, then its
      --  focused field.
      if Shell.Settings_Section > 0 then
         Guikit.Settings_Panel.Set_Active_Section (Panel, Shell.Settings_Section);
      end if;
      if Length (Shell.Settings_Focus_Key) > 0 then
         for Step in 1 .. Natural (Fields.Length) loop
            exit when Guikit.Settings_Panel.Focused_Key (Panel) = To_String (Shell.Settings_Focus_Key);
            Guikit.Settings_Panel.Move_Focus (Panel, 1);
         end loop;
      end if;
      return Panel;
   end Settings_Panel_For;

   procedure Draw_Settings_Overlay
     (Result : in out Frame;
      Shell  : Archive.UI.Shell_Snapshot;
      W      : Natural;
      H      : Natural)
   is
      Panel  : Guikit.Settings_Panel.Panel := Settings_Panel_For (Shell);
      Rects  : Guikit.Draw.Rectangle_Command_Vectors.Vector;
      Text   : Guikit.Draw.Text_Command_Vectors.Vector;
      Nodes  : Guikit.Draw.Accessibility_Node_Vectors.Vector;
      Box_X, Box_Y, Box_W, Box_H : Natural;
   begin
      Settings_Panel_Box (W, H, Box_X, Box_Y, Box_W, Box_H);
      Guikit.Settings_Panel.Build_Frame
        (Panel, Box_X, Box_Y, Box_W, Box_H, W, H,
         Shell.Focus.Region = Archive.Model.Settings_Focus, -1, -1,
         Rects, Text, Nodes);
      Append_Panel_Output (Result, Rects, Text, Nodes);
   end Draw_Settings_Overlay;

   package Line_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   --  Where a text preview's rows are drawn: the panel under its state line.
   type Preview_Box is record
      X, Y, W, H : Natural := 0;
   end record;

   function Shows_Text_Preview (Shell : Archive.UI.Shell_Snapshot) return Boolean is
     (Shell.Layout.Preview_W > 0
      and then Archive.Preview."=" (Shell.Preview_Panel.Result.Kind, Archive.Preview.Text_Preview)
      and then Length (Shell.Preview_Panel.Result.Text) > 0);

   function Preview_Text_Box (Shell : Archive.UI.Shell_Snapshot) return Preview_Box is
      Line_H : constant Positive := Archive.UI.Default_Line_Height;
      Used   : constant Natural := 44 + Line_H + 4;
   begin
      return
        (X => Shell.Layout.Preview_X + 20,
         Y => Shell.Layout.Content_Y + 36 + Line_H + 4,
         W => (if Shell.Layout.Preview_W > 32 then Shell.Layout.Preview_W - 32 else 0),
         H => (if Shell.Layout.Content_H > Used then Shell.Layout.Content_H - Used else 0));
   end Preview_Text_Box;

   --  The preview's text as its lines, without their line ends.
   function Preview_Lines (Shell : Archive.UI.Shell_Snapshot) return Line_Vectors.Vector is
      Content : constant String := To_String (Shell.Preview_Panel.Result.Text);
      Lines   : Line_Vectors.Vector;
      From    : Positive := Content'First;
   begin
      for Index in Content'Range loop
         if Content (Index) = ASCII.LF then
            Lines.Append
              (Content (From .. (if Index > From and then Content (Index - 1) = ASCII.CR then Index - 2
                                 else Index - 1)));
            From := Index + 1;
         end if;
      end loop;
      if From <= Content'Last then
         Lines.Append (Content (From .. Content'Last));
      end if;
      return Lines;
   end Preview_Lines;

   function Preview_Page_Rows (Shell : Archive.UI.Shell_Snapshot) return Natural is
     (if Shows_Text_Preview (Shell)
      then Guikit.Text_Preview.Rows_Shown (Preview_Text_Box (Shell).H, Archive.UI.Default_Line_Height)
      else 0);

   function Over_Preview (Shell : Archive.UI.Shell_Snapshot; X, Y : Integer) return Boolean is
     (Shows_Text_Preview (Shell)
      and then X >= Shell.Layout.Preview_X
      and then X < Shell.Layout.Preview_X + Shell.Layout.Preview_W
      and then Y >= Shell.Layout.Content_Y
      and then Y < Shell.Layout.Content_Y + Shell.Layout.Content_H);

   function Preview_Max_Scroll (Shell : Archive.UI.Shell_Snapshot) return Natural is
   begin
      if not Shows_Text_Preview (Shell) then
         return 0;
      end if;
      declare
         Lines : constant Line_Vectors.Vector := Preview_Lines (Shell);
         Box   : constant Preview_Box := Preview_Text_Box (Shell);

         function Line (Index : Positive) return String is (Lines (Index));
      begin
         return Guikit.Text_Preview.Max_Scroll
           (Natural
              (Guikit.Text_Preview.Wrap
                 (Natural (Lines.Length), Line'Access, Box.W, Archive.UI.Default_Line_Height).Length),
            Length (Shell.Preview_Panel.Truncated_Text) > 0, Box.H, Archive.UI.Default_Line_Height);
      end;
   end Preview_Max_Scroll;

   procedure Draw_Preview_Panel
     (Result : in out Frame;
      Shell  : Archive.UI.Shell_Snapshot;
      W      : Natural;
      H      : Natural)
   is
      Rows : Guikit.List_Panel.List_Panel_Row_Vectors.Vector;

      procedure Add_Row
        (Label  : Archive.Types.UString;
         Detail : Archive.Types.UString)
      is
      begin
         Rows.Append
           (Guikit.List_Panel.List_Panel_Row'
              (Label            => Label,
               Detail           => Detail,
               Shortcut         => To_Unbounded_String (""),
               Selected         => False,
               Enabled          => True,
               Label_Color      => Guikit.Draw.Text_Color,
               Has_Background   => False,
               Background_Color => Guikit.Draw.Pane_Color,
               Accent_Color     => Guikit.Draw.Border_Color,
               Shortcut_Color   => Guikit.Draw.Muted_Text_Color));
      end Add_Row;
      --  A text entry: its lines wrapped to the panel, scrolled and coloured
      --  as the source its name says it is, as files previews one, under the
      --  state.
      procedure Draw_Text is
         Lines : constant Line_Vectors.Vector := Preview_Lines (Shell);
         Box   : constant Preview_Box := Preview_Text_Box (Shell);
         Name  : Archive.Types.UString;

         function Line (Index : Positive) return String is (Lines (Index));
      begin
         --  The entry's name tells its language.
         for Row of Shell.Content_Rows loop
            if Archive.Types."=" (Row.Entry_Id, Shell.Preview_Panel.Entry_Id) then
               Name := Row.Name;
               exit;
            end if;
         end loop;
         Add_Text (Result.Text, Box.X, Shell.Layout.Content_Y + 36, Box.W, Archive.UI.Default_Line_Height,
                   Shell.Preview_Panel.State_Text, Guikit.Draw.Muted_Text_Color);
         Guikit.Text_Preview.Draw
           (Result.Rectangles, Result.Text, W, H, Box.X, Box.Y, Box.W, Box.H,
            Natural (Lines.Length), Line'Access,
            File_Name   => To_String (Name),
            Scroll      => Shell.Preview_Panel.Scroll,
            Note        => To_String (Shell.Preview_Panel.Truncated_Text),
            Line_Height => Archive.UI.Default_Line_Height);
      end Draw_Text;
   begin
      if Shell.Layout.Preview_W = 0 then
         return;
      elsif Shows_Text_Preview (Shell) then
         Draw_Text;
         return;
      end if;

      Add_Row (Shell.Preview_Panel.State_Text, To_Unbounded_String (""));
      if Length (Shell.Preview_Panel.Result.Text) > 0 then
         Add_Row (Shell.Preview_Panel.Result.Text, To_Unbounded_String (""));
      end if;
      if Length (Shell.Preview_Panel.Truncated_Text) > 0 then
         Add_Row (Shell.Preview_Panel.Truncated_Text, To_Unbounded_String (""));
      end if;

      Guikit.List_Panel.Draw_Frame
        (Result.Rectangles, Result.Text, Result.Accessibility,
         W, H, Shell.Layout.Preview_X + 8, Shell.Layout.Content_Y + 36,
         (if Shell.Layout.Preview_W > 16 then Shell.Layout.Preview_W - 16 else 0),
         (if Shell.Layout.Content_H > 44 then Shell.Layout.Content_H - 44 else 0),
         --  The panel's heading is drawn once, above it.
         (Title               => To_Unbounded_String (""),
          Empty_State         => Shell.Preview_Panel.State_Text,
          Line_Height         => Archive.UI.Default_Line_Height,
          Text_Padding        => 12,
          Show_Alternate_Rows => True),
         Rows,
         Draw_Chrome => False);
   end Draw_Preview_Panel;

   function Build (Shell : Archive.UI.Shell_Snapshot) return Frame is
      Result : Frame;
      W      : constant Natural := Shell.Layout.Content_W + Shell.Layout.Preview_W;
      H      : constant Natural := Shell.Layout.Status_Y + Shell.Layout.Status_H;
   begin
      Result.Layout :=
        (Width             => W,
         Height            => H,
         Toolbar_Height    => Shell.Layout.Toolbar_H,
         Bottom_Bar_Height => Shell.Layout.Status_H,
         Main_X            => 0,
         Main_Y            => Shell.Layout.Content_Y,
         Main_Width        => Shell.Layout.Content_W,
         Main_Height       => Shell.Layout.Content_H,
         Info_Pane_Width   => Shell.Layout.Preview_W,
         Command_X         => 0,
         Command_Y         => Shell.Layout.Breadcrumb_Y,
         Command_Width     => W,
         Command_Height    => Shell.Layout.Breadcrumb_H,
         Line_Height       => Archive.UI.Default_Line_Height);

      Result.Rectangles.Append
        (Guikit.Draw.Rectangle_Command'
           (X => 0, Y => 0, Width => W, Height => H, Color => Guikit.Draw.Canvas_Color));
      Result.Rectangles.Append
        (Guikit.Draw.Rectangle_Command'
           (X => 0, Y => 0, Width => W, Height => Shell.Layout.Toolbar_H,
            Color => Guikit.Draw.Toolbar_Color));
      Result.Rectangles.Append
        (Guikit.Draw.Rectangle_Command'
           (X => 0, Y => Shell.Layout.Breadcrumb_Y, Width => W, Height => Shell.Layout.Breadcrumb_H,
            Color => Guikit.Draw.Pane_Color));
      Result.Rectangles.Append
        (Guikit.Draw.Rectangle_Command'
           (X => 0, Y => Shell.Layout.Content_Y, Width => Shell.Layout.Content_W,
            Height => Shell.Layout.Content_H, Color => Guikit.Draw.Main_Color));
      if Shell.Layout.Preview_W > 0 then
         Result.Rectangles.Append
           (Guikit.Draw.Rectangle_Command'
              (X => Shell.Layout.Preview_X, Y => Shell.Layout.Content_Y,
               Width => Shell.Layout.Preview_W, Height => Shell.Layout.Content_H,
               Color => Guikit.Draw.Pane_Color));
      end if;
      Result.Rectangles.Append
        (Guikit.Draw.Rectangle_Command'
           (X => 0, Y => Shell.Layout.Status_Y, Width => W, Height => Shell.Layout.Status_H,
            Color => Guikit.Draw.Bottom_Bar_Color));

      --  The regions a screen reader reads the rest in, first, so each
      --  region comes before what it holds (Guikit.Accessibility.Tree_Of
      --  nests the nodes by their rectangles): the window, its toolbar, the
      --  list of entries (focused when the content area has the keyboard
      --  and no entry does) and the status bar.
      Add_Accessibility (Result.Accessibility, Guikit.Draw.Role_Window, 0, 0, W, H, Shell.Title);
      Add_Accessibility (Result.Accessibility, Guikit.Draw.Role_Toolbar, 0, 0, W, Shell.Layout.Toolbar_H,
                         Shell.Toolbar_Label);
      Add_Accessibility (Result.Accessibility, Guikit.Draw.Role_List, 0, Shell.Layout.Content_Y,
                         Shell.Layout.Content_W, Shell.Layout.Content_H,
                         Shell.Content_View.Accessible_Name,
                         Focused => Content_Has_Keyboard (Shell)
                                    and then not (for some Row of Shell.Content_Rows => Row.Focused));
      Add_Accessibility (Result.Accessibility, Guikit.Draw.Role_Status, 0, Shell.Layout.Status_Y,
                         W, Shell.Layout.Status_H, Shell.Status_Bar.Accessible_Name,
                         Description => Shell.Status_Bar.Text);

      --  The bottom bar, as files lays it out: the view switcher, three
      --  pictured cells, at its left, and what the archive says after it.
      declare
         Line_H   : constant Positive := Archive.UI.Default_Line_Height;
         Segments : constant Guikit.Segmented.Segment_Vectors.Vector := View_Segments (Shell);
         Switch_W : constant Natural := Natural'Min (View_Switcher_Width (Shell), W);
         Active   : constant Natural :=
           (case Shell.Content_View.Mode is
               when Archive.Types.Compact_View => 1,
               when Archive.Types.Grid_View    => 2,
               when Archive.Types.Details_View => 3);
         Glyphs   : constant array (1 .. 3) of Guikit.Glyph_Icons.Glyph_Kind :=
           [Guikit.Glyph_Icons.View_Small, Guikit.Glyph_Icons.View_Large, Guikit.Glyph_Icons.View_Details];
         Seg_Tips : Guikit.Draw.Tooltip_Command_Vectors.Vector;
         Text_X   : constant Natural := Switch_W + 12;
      begin
         Guikit.Segmented.Build_Frame
           (Segments      => Segments,
            Active        => Active,
            Region_X      => 0,
            Region_Y      => Shell.Layout.Status_Y,
            Region_Width  => Switch_W,
            Region_Height => Shell.Layout.Status_H,
            Clip_Width    => W,
            Clip_Height   => H,
            Line_Height   => Line_H,
            Hover_X       => Shell.Pointer_X,
            Hover_Y       => Shell.Pointer_Y,
            Rectangles    => Result.Rectangles,
            Text          => Result.Text,
            Tooltips      => Seg_Tips,
            Accessibility => Result.Accessibility);
         for Cell in Glyphs'Range loop
            declare
               Cell_X, Cell_W : Natural;
               Size : Natural;
            begin
               Guikit.Segmented.Cell_Bounds (Segments, 0, Switch_W, Line_H, Cell, Cell_X, Cell_W);
               Size := Natural'Min (Natural'Min (Line_H, Cell_W), Shell.Layout.Status_H);
               Guikit.Glyph_Icons.Draw
                 (Result.Triangles, W, H, Glyphs (Cell),
                  Cell_X + (Cell_W - Size) / 2,
                  Shell.Layout.Status_Y + (Shell.Layout.Status_H - Size) / 2, Size,
                  (if Segments.Element (Cell).Enabled then Guikit.Draw.Text_Color
                   else Guikit.Draw.Disabled_Text_Color));
            end;
         end loop;
         if Shell.Pointer_Rested then
            --  A tooltip command is a cell's rectangle and its text: the one
            --  under the pointer is shown.
            for Tip of Seg_Tips loop
               if Shell.Pointer_X >= Tip.X and then Shell.Pointer_X < Tip.X + Tip.Width
                 and then Shell.Pointer_Y >= Tip.Y and then Shell.Pointer_Y < Tip.Y + Tip.Height
               then
                  Draw_Tip (Result, W, H, Tip.Text, Tip.X, Shell.Layout.Status_Y, Above => True);
               end if;
            end loop;
         end if;
         Add_Text (Result.Text, Text_X, Shell.Layout.Status_Y + (Shell.Layout.Status_H - Line_H) / 2,
                   (if W > Text_X + 12 then W - Text_X - 12 else 0), Line_H, Shell.Status_Bar.Text,
                   Guikit.Draw.Muted_Text_Color);
      end;
      Draw_Path_Bar (Result, Shell, W, H);
      Draw_Search_Field (Result, Shell, W, H);
      Draw_Content (Result, Shell, W, H);
      if Shell.Layout.Preview_W > 0 then
         Add_Text (Result.Text, Shell.Layout.Preview_X + 12, Shell.Layout.Content_Y + 8,
                   Shell.Layout.Preview_W - 24, 22, Shell.Preview_Label);
         Draw_Preview_Panel (Result, Shell, W, H);
      end if;

      --  The toolbar's buttons: a picture each, lit under the pointer, and
      --  named by a tooltip once the pointer has rested on one.
      for Button of Toolbar_Buttons (Shell, W) loop
         declare
            Hovered : constant Boolean :=
              Shell.Pointer_X >= Button.X and then Shell.Pointer_X < Button.X + Button.Width
              and then Shell.Pointer_Y >= Button.Y and then Shell.Pointer_Y < Button.Y + Button.Height;
            Inset   : constant Natural := Button.Width / 6;
         begin
            if Hovered and then Button.Enabled then
               Result.Rectangles.Append
                 (Guikit.Draw.Rectangle_Command'
                    (X => Button.X, Y => Button.Y, Width => Button.Width, Height => Button.Height,
                     Color => Guikit.Draw.Hover_Color));
            end if;
            Guikit.Glyph_Icons.Draw
              (Result.Triangles, W, H, Button.Glyph, Button.X + Inset, Button.Y + Inset,
               (if Button.Width > 2 * Inset then Button.Width - 2 * Inset else 0),
               (if Button.Enabled then Guikit.Draw.Text_Color else Guikit.Draw.Disabled_Text_Color));
            Add_Accessibility
              (Result.Accessibility, Guikit.Draw.Role_Button, Button.X, Button.Y, Button.Width, Button.Height,
               Button.Label, Enabled => Button.Enabled);
            if Hovered and then Shell.Pointer_Rested and then not Shell.Toolbar_Overflow_Open then
               Draw_Tip (Result, W, H, Button.Label, Button.X, Button.Y + Button.Height, Above => False);
            end if;
         end;
      end loop;

      if Shell.Toolbar_Overflow_Open then
         declare
            Rows : constant Toolbar_Button_Vectors.Vector := Toolbar_Overflow_Rows (Shell, W);
         begin
            if not Rows.Is_Empty then
               Guikit.Widgets.Draw_Menu_Panel
                 (Result.Overlay_Rectangles, W, H, Rows.First_Element.X, Rows.First_Element.Y,
                  Rows.First_Element.Width,
                  Rows.Last_Element.Y + Rows.Last_Element.Height - Rows.First_Element.Y,
                  Guikit.Draw.Overlay_Color, Guikit.Draw.Border_Color);
               --  A menu of the commands that did not fit, named as the
               --  button that opened it.
               Add_Accessibility
                 (Result.Accessibility, Guikit.Draw.Role_Menu, Rows.First_Element.X, Rows.First_Element.Y,
                  Rows.First_Element.Width, Rows.Last_Element.Y + Rows.Last_Element.Height - Rows.First_Element.Y,
                  Shell.Toolbar_More_Label);
               for Row of Rows loop
                  declare
                     Inner_W : constant Natural := Row.Width - 2 * Toolbar_Button_Padding;
                     Keys_W  : constant Natural := Natural'Min (Text_Width (Row.Shortcut), Inner_W);
                  begin
                     Add_Text
                       (Result.Overlay_Text, Row.X + Toolbar_Button_Padding, Row.Y + 4,
                        Inner_W - Keys_W, Archive.UI.Default_Line_Height, Row.Label,
                        (if Row.Enabled then Guikit.Draw.Text_Color else Guikit.Draw.Disabled_Text_Color));
                     --  The command's shortcut, at the row's far side.
                     if Keys_W > 0 then
                        Add_Text
                          (Result.Overlay_Text, Row.X + Toolbar_Button_Padding + Inner_W - Keys_W, Row.Y + 4,
                           Keys_W, Archive.UI.Default_Line_Height, Row.Shortcut,
                           (if Row.Enabled then Guikit.Draw.Muted_Text_Color
                            else Guikit.Draw.Disabled_Text_Color));
                     end if;
                  end;
                  Add_Accessibility
                    (Result.Accessibility, Guikit.Draw.Role_Menu_Item, Row.X, Row.Y, Row.Width, Row.Height,
                     Row.Label, Enabled => Row.Enabled);
               end loop;
            end if;
         end;
      end if;

      if Shell.Dialog.Visible then
         Guikit.Widgets.Draw_Menu_Panel
           (Result.Overlay_Rectangles, W, H, W / 4, H / 4, W / 2, H / 4,
            Guikit.Draw.Overlay_Color, Guikit.Draw.Border_Color);
         Add_Text (Result.Overlay_Text, W / 4 + 16, H / 4 + 16, W / 2 - 32, 24, Shell.Dialog.Title);
         Add_Accessibility
           (Result.Accessibility, Guikit.Draw.Role_Dialog, W / 4, H / 4, W / 2, H / 4,
            Shell.Dialog.Accessible_Name);
         if Shell.Dialog.Takes_Path then
            --  The dialog's one field: the typed path, scrolled so its caret
            --  shows, with the caret where the drawn text has it (on the left
            --  of a right-to-left path's text), and what to do underneath.
            declare
               Line_H  : constant Positive := Archive.UI.Default_Line_Height;
               Field_X : constant Natural := W / 4 + 16;
               Field_Y : constant Natural := H / 4 + 56;
               Field_W : constant Natural := (if W / 2 > 32 then W / 2 - 32 else 0);
               Field_H : constant Natural := Line_H + 8;
               Text_W  : constant Natural := (if Field_W > 12 then Field_W - 12 else 0);
               Typed   : constant String := To_String (Shell.Dialog.Text);
               View    : constant Guikit.Text_Fields.View :=
                 Guikit.Text_Fields.View_Of (Typed, Shell.Dialog.Cursor, Text_W, Line_H, Caret_Width => 2);
            begin
               Guikit.Widgets.Draw_Input_Field
                 (Result.Overlay_Rectangles, W, H, Field_X, Field_Y, Field_W, Field_H,
                  Guikit.Draw.Input_Color, Guikit.Draw.Selection_Color);
               if Text_W > 0 and then Typed'Length > View.Skip_Bytes then
                  Result.Overlay_Text.Append
                    (Guikit.Draw.Text_Command'
                       (X            => Field_X + 6,
                        Y            => Field_Y + 4,
                        Width        => Text_W,
                        Height       => Line_H,
                        Text         => To_Unbounded_String (Typed (Typed'First + View.Skip_Bytes .. Typed'Last)),
                        Color        => Guikit.Draw.Text_Color,
                        Truncated    => False,
                        Scale_To_Box => False,
                        Align_End    => False,
                        Italic       => False,
                        Mirror_Glyph => False,
                        Cut_Columns  => View.Cut_Columns,
                        Clip_Bottom  => 0));
               end if;
               Guikit.Widgets.Draw_Caret
                 (Result.Overlay_Rectangles, W, H, Field_X + 6 + View.Caret_X, Field_Y + 4, 2, Line_H,
                  Guikit.Draw.Text_Color);
               Add_Text
                 (Result.Overlay_Text, Field_X, Field_Y + Field_H + 8, Field_W, Line_H, Shell.Dialog.Hint,
                  Guikit.Draw.Muted_Text_Color);
               --  The field holds the keyboard: read as the path typed (as
               --  the palette's field reads its query), described by the
               --  hint under it.
               Add_Accessibility
                 (Result.Accessibility, Guikit.Draw.Role_Text_Input, Field_X, Field_Y, Field_W, Field_H,
                  Shell.Dialog.Text, Description => Shell.Dialog.Hint, Focused => True);
            end;
         end if;
      elsif Shell.Overlay.Visible then
         if Shell.Overlay.Active = Archive.Model.Command_Palette_Overlay then
            Draw_Command_Palette (Result, Shell, W, H);
         elsif Shell.Overlay.Active = Archive.Model.Settings_Overlay then
            Draw_Settings_Overlay (Result, Shell, W, H);
         else
            Guikit.Widgets.Draw_Menu_Panel
              (Result.Overlay_Rectangles, W, H, W / 5, H / 5, (W * 3) / 5, (H * 3) / 5,
               Guikit.Draw.Overlay_Color, Guikit.Draw.Border_Color);
            Add_Text (Result.Overlay_Text, W / 5 + 16, H / 5 + 16, (W * 3) / 5 - 32, 24,
                      Shell.Overlay.Accessible_Name);
         end if;
      end if;

      return Result;
   end Build;

   function To_Submission (Rendered : Frame) return Guikit.Vulkan.Submission_Batch is
      Text : Guikit.Draw.Text_Render_Result;
   begin
      Text.Status := Guikit.Draw.Text_Render_Font_Not_Loaded;
      return To_Submission (Rendered, Text);
   end To_Submission;

   function To_Submission
     (Rendered : Frame;
      Text     : Guikit.Draw.Text_Render_Result) return Guikit.Vulkan.Submission_Batch is
   begin
      return Guikit.Vulkan.Build_Submission
        (Rendered.Rectangles, Rendered.Triangles, Rendered.Icons,
         Rendered.Overlay_Rectangles, Rendered.Layout, Guikit.Draw.Theme_Dark, Text);
   end To_Submission;

   function Validate (Rendered : Frame) return Frame_Validation is
      Batch : constant Guikit.Vulkan.Submission_Batch := To_Submission (Rendered);
      Rects : constant Natural := Natural (Rendered.Rectangles.Length);
      Texts : constant Natural := Natural (Rendered.Text.Length) + Natural (Rendered.Overlay_Text.Length);
      Nodes : constant Natural := Natural (Rendered.Accessibility.Length);
   begin
      return
        (Valid               => Rendered.Layout.Width > 0
                                and then Rendered.Layout.Height > 0
                                and then Rects >= 5
                                --  The toolbar's buttons are pictures: a
                                --  shell with no archive shows little text.
                                and then Texts >= 1
                                and then not Rendered.Triangles.Is_Empty
                                and then Nodes >= 4
                                and then Natural (Batch.Vertices.Length) > 0,
         Rectangle_Count     => Rects + Natural (Rendered.Overlay_Rectangles.Length),
         Text_Count          => Texts,
         Accessibility_Count => Nodes,
         Vertex_Count        => Natural (Batch.Vertices.Length));
   end Validate;
   procedure Mirror (Item : in out Frame; Width : Natural) is
   begin
      Guikit.Mirroring.Mirror (Item.Rectangles, Width);
      Guikit.Mirroring.Mirror (Item.Triangles, Width);
      Guikit.Mirroring.Mirror (Item.Text, Width);
      Guikit.Mirroring.Mirror (Item.Icons, Width);
      Guikit.Mirroring.Mirror (Item.Overlay_Rectangles, Width);
      Guikit.Mirroring.Mirror (Item.Overlay_Text, Width);
      Guikit.Mirroring.Mirror (Item.Accessibility, Width);
   end Mirror;

end Archive.GUI_Frame;
