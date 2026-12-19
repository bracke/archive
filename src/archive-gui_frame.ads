with Ada.Containers.Vectors;

with Guikit.Command_Palette;
with Guikit.Item_Grid;
with Guikit.Settings_Panel;
with Guikit.Draw;
with Guikit.Glyph_Icons;
with Guikit.Vulkan;

with Archive.Commands;
with Archive.Types;
with Archive.UI;

package Archive.GUI_Frame is
   type Frame is record
      Layout             : Guikit.Draw.Layout_Metrics;
      Rectangles         : Guikit.Draw.Rectangle_Command_Vectors.Vector;
      Triangles          : Guikit.Draw.Triangle_Command_Vectors.Vector;
      Text               : Guikit.Draw.Text_Command_Vectors.Vector;
      Icons              : Guikit.Draw.Icon_Command_Vectors.Vector;
      Overlay_Rectangles : Guikit.Draw.Rectangle_Command_Vectors.Vector;
      Overlay_Text       : Guikit.Draw.Text_Command_Vectors.Vector;
      Accessibility      : Guikit.Draw.Accessibility_Node_Vectors.Vector;
   end record;

   type Frame_Validation is record
      Valid               : Boolean := False;
      Rectangle_Count     : Natural := 0;
      Text_Count          : Natural := 0;
      Accessibility_Count : Natural := 0;
      Vertex_Count        : Natural := 0;
   end record;

   function Build (Shell : Archive.UI.Shell_Snapshot) return Frame;

   --  Whether a window position is over the preview panel while it shows a
   --  text entry: where the wheel scrolls the preview.
   --
   --  @param Shell The shell shown.
   --  @param X The position's column.
   --  @param Y The position's row.
   --  @return True over a text preview.
   function Over_Preview (Shell : Archive.UI.Shell_Snapshot; X, Y : Integer) return Boolean;

   --  How many rows of a text preview the panel shows at once: a page.
   --
   --  @param Shell The shell shown.
   --  @return Rows; 0 when no text is shown.
   function Preview_Page_Rows (Shell : Archive.UI.Shell_Snapshot) return Natural;

   --  Whether a window position is over the content list: where the wheel
   --  scrolls it.
   --
   --  @param Shell The shell shown.
   --  @param X The position's column.
   --  @param Y The position's row.
   --  @return True over the content region.
   function Over_Content (Shell : Archive.UI.Shell_Snapshot; X, Y : Integer) return Boolean;

   --  How far apart the content list's rows are: it scrolls by whole rows.
   --
   --  @param Shell The shell shown.
   --  @return The row step in pixels.
   function Content_Row_Step (Shell : Archive.UI.Shell_Snapshot) return Positive;

   --  How far the content list scrolls: until its last row is the last in
   --  view.
   --
   --  @param Shell The shell shown.
   --  @return The greatest scroll offset in pixels; 0 when all fits.
   function Content_Max_Scroll (Shell : Archive.UI.Shell_Snapshot) return Natural;

   --  The content list's scroll that shows the entry at Position whole:
   --  the shell's own when it already is.
   --
   --  @param Shell The shell shown.
   --  @param Position The entry's place among the content rows.
   --  @return The scroll offset in pixels.
   function Content_Scroll_Revealing
     (Shell    : Archive.UI.Shell_Snapshot;
      Position : Positive)
      return Natural;

   --  How far the preview panel's text scrolls, in wrapped rows: until its
   --  last row is the panel's last.
   --
   --  @param Shell The shell shown.
   --  @return The greatest scroll offset; 0 when all fits or no text is shown.
   function Preview_Max_Scroll (Shell : Archive.UI.Shell_Snapshot) return Natural;

   --  Mirror a frame for a right-to-left interface: every command reflected
   --  across the vertical centre of a frame Width pixels wide
   --  (Guikit.Mirroring.Mirror), text kept in its reading order.
   --
   --  @param Item The frame, drawn left to right.
   --  @param Width The frame's width in pixels.
   procedure Mirror (Item : in out Frame; Width : Natural);

   --  One toolbar button where the frame draws it. Drawing and click
   --  hit-testing both come from Toolbar_Buttons, so they cannot disagree.
   type Toolbar_Button is record
      X, Y, Width, Height : Natural := 0;
      Command : Archive.Commands.Command_Id := Archive.Commands.No_Command;
      Enabled : Boolean := False;
      Label   : Archive.Types.UString;
      --  The command's shortcut as shown, for a row of the overflow menu.
      Shortcut : Archive.Types.UString;
      More    : Boolean := False;
      --  The button that opens the overflow menu, not a command.
      Glyph   : Guikit.Glyph_Icons.Glyph_Kind := Guikit.Glyph_Icons.Menu;
      --  The picture the button shows; its Label is its tooltip and its name.
   end record;

   package Toolbar_Button_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Toolbar_Button);

   --  The toolbar's buttons, each as wide as its label, left to right. When
   --  they do not all fit a window Width wide, the last place holds a More
   --  button that opens the rest.
   function Toolbar_Buttons
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Toolbar_Button_Vectors.Vector;

   --  The commands that did not fit, as rows of the overflow menu under the
   --  More button (empty when everything fits).
   function Toolbar_Overflow_Rows
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Toolbar_Button_Vectors.Vector;

   --  The command palette as the frame draws it -- its rows, typed query and
   --  highlighted row -- so input reads the same result the user sees.
   --  One folder of the path bar: where it is drawn, and the directory a
   --  click on it shows.
   type Path_Crumb is record
      X, Y, Width, Height : Natural := 0;
      Directory : Archive.Types.Entry_Id := Archive.Types.No_Entry;
      Name      : Archive.Types.UString;
   end record;

   package Path_Crumb_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Path_Crumb);

   --  The path bar's folders as drawn, from the archive's root to the
   --  directory shown; the leading ones are left out when they do not fit.
   --
   --  @param Shell The shell snapshot.
   --  @param Width The window's width.
   --  @return The folders shown, left to right.
   function Path_Crumbs
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural)
      return Path_Crumb_Vectors.Vector;

   --  The search field's box, at the toolbar's end after the path bar.
   --
   --  @param Shell The shell snapshot.
   --  @param Width The window's width.
   --  @param X The box's left edge.
   --  @param Y The box's top edge.
   --  @param W The box's width, 0 when the toolbar is hidden or too narrow.
   --  @param H The box's height.
   procedure Search_Box
     (Shell : Archive.UI.Shell_Snapshot;
      Width : Natural;
      X, Y, W, H : out Natural);

   --  The command of the view switcher's cell at a point of the bottom bar.
   --
   --  @param Shell The shell snapshot.
   --  @param X The point's column.
   --  @param Y The point's row.
   --  @return The view's command, or No_Command when the point is on no cell.
   function View_Command_At
     (Shell : Archive.UI.Shell_Snapshot;
      X, Y  : Integer)
      return Archive.Commands.Command_Id;

   function Command_Palette_For (Shell : Archive.UI.Shell_Snapshot) return Guikit.Command_Palette.Palette;

   --  The content area's item cells, as drawn and as clicks hit-test them.
   function Content_Cells (Shell : Archive.UI.Shell_Snapshot) return Guikit.Item_Grid.Item_Layout_Vectors.Vector;

   --  The settings panel as drawn (fields and values), and where it is drawn.
   function Settings_Panel_For (Shell : Archive.UI.Shell_Snapshot) return Guikit.Settings_Panel.Panel;
   procedure Settings_Panel_Box
     (Width, Height : Natural;
      X, Y, W, H    : out Natural);

   --  Where the palette is drawn in a Width x Height window.
   procedure Command_Palette_Box
     (Width, Height : Natural;
      X, Y, W, H    : out Natural);
   function To_Submission (Rendered : Frame) return Guikit.Vulkan.Submission_Batch;

   --  The same, with the frame's text rasterized.
   --
   --  The version above draws no text: it exists for the structural checks,
   --  which run with no font loaded and only look at geometry. A window has a
   --  renderer and passes the glyphs it built here.
   --
   --  @param Rendered The frame to submit.
   --  @param Text Glyphs built from the frame's text commands.
   --  @return Submission batch including the text.
   function To_Submission
     (Rendered : Frame;
      Text     : Guikit.Draw.Text_Render_Result) return Guikit.Vulkan.Submission_Batch;
   function Validate (Rendered : Frame) return Frame_Validation;
end Archive.GUI_Frame;
