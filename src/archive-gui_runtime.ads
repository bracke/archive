with A11y.Hosts;

with Guikit.Draw;
with Guikit.Input;

with Archive.Commands;
with Archive.Extraction.Service;
with Archive.GUI_Frame;
with Archive.Model;
with Archive.Operations.Opening;
with Archive.UI;
with Archive.Types;
with Archive.Writes.Dispatch;
with Archive.Writes.Service;

package Archive.GUI_Runtime is
   type Runtime_State is private;

   type Validation_Result is record
      Ready : Boolean := False;
      Reason_Key : Archive.Types.UString;
   end record;

   procedure Initialize
     (Runtime : out Runtime_State;
      Locale  : String := "";
      Width   : Natural := 1280;
      Height  : Natural := 800);

   function Snapshot (Runtime : Runtime_State) return Archive.UI.Shell_Snapshot;
   function Render_Frame (Runtime : Runtime_State) return Archive.GUI_Frame.Frame;
   function Model (Runtime : Runtime_State) return Archive.Model.Application_Model;
   --  The model's change revision, read without copying the whole model, so the
   --  render loop can cheaply detect any state change per frame.
   function Revision (Runtime : Runtime_State) return Archive.Types.Generation_Id;

   --  The font setting in effect: a font file, or "" for automatic.
   --
   --  @param Runtime The runtime.
   --  @return The setting's font path.
   function Font_Setting (Runtime : Runtime_State) return String;

   --  How many copies the model has made (Archive.Model.Copy_Count), read
   --  without copying the model.
   --
   --  @param Runtime The runtime.
   --  @return The number of completed copies.
   function Copy_Count (Runtime : Runtime_State) return Natural;

   --  The text the last copy made (Archive.Model.Last_Copy_Text).
   --
   --  @param Runtime The runtime.
   --  @return The copied text, or "".
   function Last_Copy_Text (Runtime : Runtime_State) return String;

   --  Whether typed text goes into a field: a path dialog or the command
   --  palette's query. Arrow keys then move a caret, not the selection, so a
   --  mirrored window leaves them as they are.
   --
   --  @param Runtime The runtime.
   --  @return True while a text field takes the keyboard.
   function Editing_Text (Runtime : Runtime_State) return Boolean;
   procedure Start_Open_Archive
     (Runtime : in out Runtime_State;
      Path    : String);
   function Drain_Operations
     (Runtime : in out Runtime_State)
      return Archive.Operations.Opening.Drain_Result;
   function Open_Operation_Status
     (Runtime : Runtime_State)
      return Archive.Operations.Opening.Operation_Status;
   function Validate (Runtime : Runtime_State) return Validation_Result;

   procedure Resize
     (Runtime : in out Runtime_State;
      Width   : Natural;
      Height  : Natural);

   function Dispatch_Command
     (Runtime : in out Runtime_State;
      Command : Archive.Commands.Command_Id;
      Source  : Archive.UI.Dispatch_Source)
      return Archive.UI.Dispatch_Result;

   function Dispatch_Shortcut
     (Runtime   : in out Runtime_State;
      Key       : Guikit.Input.Key_Code;
      Modifiers : Guikit.Input.Modifier_Set)
      return Archive.UI.Dispatch_Result;

   function Execute_Palette_Command
     (Runtime    : in out Runtime_State;
      Identifier : String)
      return Archive.UI.Dispatch_Result;

   procedure Complete_Open_Dialog
     (Runtime : in out Runtime_State;
      Path    : String);

   procedure Complete_Add_File_Dialog
     (Runtime     : in out Runtime_State;
      Host_Source : String;
      Target_Path : String);

   procedure Complete_Add_Directory_Dialog
     (Runtime     : in out Runtime_State;
      Host_Source : String;
      Target_Path : String);

   procedure Complete_Replace_File_Dialog
     (Runtime     : in out Runtime_State;
      Host_Source : String);

   procedure Complete_Rename_Dialog
     (Runtime          : in out Runtime_State;
      Replacement_Path : String);

   function Complete_Save_As_Dialog
     (Runtime     : in out Runtime_State;
      Destination : String;
      Method      : Archive.Writes.Dispatch.Zip_Method :=
        Archive.Writes.Dispatch.Zip_Deflate_Method;
      Overwrite   : Boolean := False)
      return Archive.Writes.Service.Save_Result;

   function Complete_Extraction_Dialog
     (Runtime          : in out Runtime_State;
      Destination_Root : String;
      Overwrite        : Boolean := False;
      Check_Identity   : Boolean := True)
      return Archive.Extraction.Service.Extract_Result;

   --  Window input, in the order it arrived. A path dialog takes typed text,
   --  Backspace and Enter; the command palette takes typed text, Backspace,
   --  Up/Down and Enter; anything else goes to Dispatch_Shortcut (Escape,
   --  Tab focus, content navigation, command shortcuts). Ctrl+F puts the
   --  keyboard in the search field, which then takes typed text and the
   --  editing keys; Escape there clears the filter, then leaves the field,
   --  and Enter or Tab leaves it with the filter kept.
   procedure Key_Pressed
     (Runtime   : in out Runtime_State;
      Key       : Guikit.Input.Key_Code;
      Modifiers : Guikit.Input.Modifier_Set);

   --  Text typed into whatever field has the keyboard (UTF-8).
   procedure Text_Typed
     (Runtime : in out Runtime_State;
      Text    : String);

   --  A left click at a window position: a toolbar button runs its command;
   --  a palette row runs its command; a settings control changes its setting;
   --  an entry is selected (Ctrl adds or removes it), and a double click
   --  activates it.
   procedure Clicked
     (Runtime   : in out Runtime_State;
      X, Y      : Integer;
      Double    : Boolean := False;
      Modifiers : Guikit.Input.Modifier_Set := Guikit.Input.No_Modifiers);

   --  Keep the content list on what the keyboard is at: when the focused
   --  entry has changed since the last call, scroll just far enough to show
   --  it whole; when the directory has, start from its top. A list the wheel
   --  moved away from its focused entry stays where the wheel put it. The
   --  window calls this after input and each time round its loop.
   --
   --  @param Runtime The window's runtime.
   procedure Follow_Focus (Runtime : in out Runtime_State);

   --  The wheel turned at a window position: over the preview panel's text
   --  it scrolls the text, over the content list the list, each as far as
   --  its ends; anywhere else, or under a dialog, menu or overlay, it does
   --  nothing.
   --
   --  @param Runtime The window's runtime.
   --  @param X The pointer's column.
   --  @param Y The pointer's row.
   --  @param Rows Rows to scroll by: positive towards the text's end.
   procedure Scrolled
     (Runtime : in out Runtime_State;
      X, Y    : Integer;
      Rows    : Integer);

   --  Tell the runtime where the pointer is, so a frame lights what is under
   --  it and, once it has rested, names it in a tooltip.
   --
   --  @param Runtime The window's runtime.
   --  @param X The pointer's column, -1 when it is not over the window.
   --  @param Y The pointer's row.
   --  @param Rested Whether the pointer has stood still long enough for a
   --    tooltip.
   --  @param Changed True when the next frame differs for it: the caller
   --    then draws one.
   procedure Pointer_Moved
     (Runtime : in out Runtime_State;
      X, Y    : Integer;
      Rested  : Boolean;
      Changed : out Boolean);

   --  Carry out a screen reader's request as the click it stands for, at
   --  the centre of its node: a focus or select request is the single
   --  click (an entry selected, a button pressed), and an activate request
   --  on an entry the double click that opens it.
   --
   --  @param Runtime The window's runtime.
   --  @param Item The request: Item.Node indexes Nodes, Item.Bounds is its
   --    rectangle as shown, in frame pixels.
   --  @param Nodes The accessibility nodes of the frame the request was for.
   --  @param Mirrored True when that frame was mirrored for a right-to-left
   --    layout: its rectangles are reflected back before hit-testing.
   procedure Accessibility_Request
     (Runtime  : in out Runtime_State;
      Item     : A11y.Hosts.Request;
      Nodes    : Guikit.Draw.Accessibility_Node_Vectors.Vector;
      Mirrored : Boolean := False);

   procedure Request_Close (Runtime : in out Runtime_State);
   function Runtime_Report (Runtime : Runtime_State) return String;

private
   type Open_Coordinator_Access is access Archive.Operations.Opening.Coordinator;

   type Runtime_State is record
      App_Model : Archive.Model.Application_Model;
      Config    : Archive.UI.Shell_Configuration;
      Open_Coord : Open_Coordinator_Access;
      Started   : Boolean := False;
      Pointer_X : Integer := -1;
      Pointer_Y : Integer := -1;
      Pointer_Rested : Boolean := False;
      Filter_Editing : Boolean := False;
      Filter_Cursor  : Natural := 0;
      Preview_Scroll : Natural := 0;
      Preview_Scroll_Entry      : Archive.Types.Entry_Id := Archive.Types.No_Entry;
      Preview_Scroll_Generation : Archive.Types.Generation_Id := Archive.Types.No_Generation;
      --  How far the text preview is scrolled, and the preview it was
      --  scrolled in: another one starts at its top.
      Content_Scroll : Natural := 0;
      --  How far the content list is scrolled, in pixels.
      Followed_Revision  : Archive.Types.Generation_Id := Archive.Types.No_Generation;
      Followed_Entry     : Archive.Types.Entry_Id := Archive.Types.No_Entry;
      Followed_Directory : Archive.Types.Entry_Id := Archive.Types.No_Entry;
      --  The model, focused entry and directory the list last followed.
      View_Changes   : Archive.Types.Generation_Id := 0;
      --  Changes a frame shows that are not the model's, counted so the
      --  revision tells them too.
   end record;
end Archive.GUI_Runtime;
