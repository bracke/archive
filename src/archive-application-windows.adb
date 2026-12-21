with Ada.Containers.Vectors;
with Ada.Environment_Variables;
with Ada.Unchecked_Deallocation;

with A11y.Hosts;

with Guikit.Accessibility;
with Guikit.Accessibility.Session;
with Guikit.Draw;
with Guikit.Error_Log;
with Guikit.Input;
with Guikit.Layout;
with Guikit.Mirroring;
with Guikit.Startup_Report;
with Guikit.Text;
with Guikit.Utf8;

with Archive.Commands;
with Archive.Fonts;

with Glfw;
with Glfw.Input.Keys;
with Glfw.Input.Mouse;
with Glfw.Windows.Full_Screen;
with Glfw.Windows;
with Glfw.Windows.Clipboard;
with Glfw.Windows.Native;
with Glfw.Windows.Vulkan;

with Archive.GUI_Frame;
with Archive.GUI_Runtime;
with Archive.Localization;
with Archive.Model;
with Archive.Operations.Opening;
with Archive.UI;
with Archive.Window_Icon;

package body Archive.Application.Windows is
   use Ada.Strings.Unbounded;
   use type Glfw.Size;
   use type Guikit.Vulkan.Vulkan_Status;
   use type Archive.Operations.Opening.Operation_Status;
   use type Archive.Commands.Command_Id;
   use type Archive.Types.Generation_Id;

   --  The window, as the screen reader knows it (Guikit.Accessibility.Session).
   Window_Id : constant Guikit.Accessibility.Window_Id := 1;

   Event_Wait_Timeout : constant Duration := 0.016;
   --  The loop always waits just a frame's worth: the Render_Cache below already
   --  skips the build/submit/present path for unchanged frames, so idle CPU stays
   --  near zero regardless. A short wait keeps input prompt (once we stop
   --  presenting the compositor stops waking us, so a long block genuinely delays
   --  keystrokes) and also lets the async open worker -- which signals internally,
   --  not through a window event -- be polled while it runs.

   --  Lets Render_Once leave an unchanged frame on screen instead of rebuilding
   --  and re-presenting it every wake. The frame is a pure function of the model,
   --  so it is invalidated only when the async open worker publishes a change or
   --  the window is resized.
   --  Present-grace window: after any change, keep presenting every frame for a
   --  short spell rather than stopping the instant the frame is unchanged.
   --  Presenting keeps us on the compositor's frame clock (which paces input at
   --  the display rate); once we stop, the first interaction after an idle gap
   --  stalls. ~24 frames is ~0.4s at 60fps, then a truly idle window stops.
   Present_Grace_Frames : constant := 24;

   type Render_Cache is record
      Presented_Once : Boolean := False;
      Frame_Valid    : Boolean := False;
      Last_Width     : Natural := 0;
      Last_Height    : Natural := 0;
      Present_Grace  : Natural := 0;
      Cached_Frame   : Archive.GUI_Frame.Frame;
      --  Model revision Cached_Frame was built at. Any model mutation bumps the
      --  revision (via Touch), so comparing it makes frame invalidation automatic
      --  rather than relying on every mutation site to signal a change.
      Cached_Revision : Archive.Types.Generation_Id := 0;
   end record;

   --  One text renderer for the process, brought up the first time a frame is
   --  drawn. It holds the font, its fallbacks and the glyph atlas, all of which
   --  outlive any single frame, and Guikit.Text.Renderer is limited, so it
   --  cannot live in the per-window cache record that gets copied about.
   --  What a frame carries when there is no font: the same thing the structural
   --  checks use, so the window falls back to exactly its old behaviour.
   function Unrendered_Text return Guikit.Draw.Text_Render_Result is
      Result : Guikit.Draw.Text_Render_Result;
   begin
      Result.Status := Guikit.Draw.Text_Render_Font_Not_Loaded;
      return Result;
   end Unrendered_Text;

   Text_Renderer : Guikit.Text.Renderer;
   Text_Ready    : Boolean := False;
   Text_Tried    : Boolean := False;
   --  The font setting the text was loaded for.
   Text_Font     : Ada.Strings.Unbounded.Unbounded_String;

   --  Load the font once, and again when the font setting changes. A machine
   --  with no font it can read is not an error worth refusing to start over:
   --  the window still draws, without text, which is what it did before there
   --  was a renderer at all.
   procedure Ensure_Text_Ready (Font_Setting : String);

   procedure Ensure_Text_Ready (Font_Setting : String) is
      use type Guikit.Draw.Text_Render_Status;
   begin
      if Text_Tried and then Ada.Strings.Unbounded.To_String (Text_Font) = Font_Setting then
         return;
      end if;

      Text_Tried := True;
      Text_Font := Ada.Strings.Unbounded.To_Unbounded_String (Font_Setting);

      if Archive.Fonts.Primary_For (Font_Setting) = "" then
         --  Said once, in the log: the window then shows no text, and the
         --  log is where whoever helps the user can see why.
         Guikit.Error_Log.Write (Archive.Localization.Text ("log.no_font"));
         return;
      end if;

      Text_Ready :=
        Guikit.Text.Initialize
          (R              => Text_Renderer,
           Font_Path      => Archive.Fonts.Primary_For (Font_Setting),
           Fallback_Paths => Archive.Fonts.Fallbacks,
           --  Sized from the layouts' line height, as files does: the font at
           --  four fifths of it, the cell at the advance layouts measure with.
           Pixel_Size     => Archive.UI.Default_Line_Height * 4 / 5,
           Cell_Width     => Guikit.Layout.Caret_Advance_Width (Archive.UI.Default_Line_Height),
           Cell_Height    => Archive.UI.Default_Line_Height,
           Atlas_Width    => 1024,
           Atlas_Height   => 1024) = Guikit.Draw.Text_Render_Success;
   end Ensure_Text_Ready;

   --  Window input in arrival order: the callbacks only queue it, and the
   --  render loop hands each event to the runtime between frames.
   type Input_Kind is (Key_Input, Text_Input, Click_Input, Scroll_Input);

   type Input_Event is record
      Kind      : Input_Kind := Text_Input;
      Key       : Guikit.Input.Key_Code := Guikit.Input.Key_Unknown;
      Modifiers : Guikit.Input.Modifier_Set := Guikit.Input.No_Modifiers;
      Text      : Unbounded_String;
      X, Y      : Integer := 0;
      Double    : Boolean := False;
      Rows      : Integer := 0;
      --  A turn of the wheel, in rows: positive towards the end.
   end record;

   package Input_Event_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Input_Event);

   --  A mouse whose switch bounces reports a second press microseconds after
   --  the real one; presses closer together than this are one click.
   Click_Bounce : constant Glfw.Seconds := 0.04;

   --  A tooltip shows once the pointer has stood this long within
   --  Tooltip_Slop pixels, as files' do.
   Tooltip_Rest : constant Glfw.Seconds := 0.5;
   Tooltip_Slop : constant := 4;

   --  A second click this soon after the first, near it, is a double click.
   Double_Click_Time : constant Glfw.Seconds := 0.4;
   Double_Click_Slop : constant := 4;

   type Desktop_Window is new Glfw.Windows.Window with record
      Pending     : Input_Event_Vectors.Vector;
      --  Where the window was before F11 made it full screen.
      Windowed    : Glfw.Windows.Full_Screen.Windowed_Place;
      Copies_Seen : Natural := 0;
      --  The model's copies already written to the system clipboard.
      Mouse_X     : Integer := 0;
      Mouse_Y     : Integer := 0;
      Have_Press  : Boolean := False;
      Last_Press  : Glfw.Seconds := 0.0;
      Press_X     : Integer := 0;
      Press_Y     : Integer := 0;
      Mouse_Inside : Boolean := False;
      --  Whether the pointer is over the window.
      Wheel_Rest  : Long_Float := 0.0;
      --  The part of a row a touchpad's fine scrolling has not yet made up.
      Rest_X      : Integer := 0;
      Rest_Y      : Integer := 0;
      Moved_At    : Glfw.Seconds := 0.0;
      --  Where and when the pointer last moved more than a tremor: it has
      --  rested, for a tooltip, once Tooltip_Rest has passed since.
      Live_Runtime : access Archive.GUI_Runtime.Runtime_State := null;
      Live_Vulkan  : access Guikit.Vulkan.Vulkan_Renderer := null;
      Live_Cache   : access Render_Cache := null;
      Waiting      : Boolean := False;
      --  What the running loop draws with, and whether it is inside its
      --  wait for events: the only time Refresh may draw.
   end record;
   type Window_Access is access all Desktop_Window;

   overriding procedure Character_Entered
     (Object : not null access Desktop_Window;
      Char   : Wide_Wide_Character);
   overriding procedure Key_Changed
     (Object   : not null access Desktop_Window;
      Key      : Glfw.Input.Keys.Key;
      Scancode : Glfw.Input.Keys.Scancode;
      Action   : Glfw.Input.Keys.Action;
      Mods     : Glfw.Input.Keys.Modifiers);
   overriding procedure Mouse_Button_Changed
     (Object : not null access Desktop_Window;
      Button : Glfw.Input.Mouse.Button;
      State  : Glfw.Input.Button_State;
      Mods   : Glfw.Input.Keys.Modifiers);
   overriding procedure Mouse_Position_Changed
     (Object : not null access Desktop_Window;
      X      : Glfw.Input.Mouse.Coordinate;
      Y      : Glfw.Input.Mouse.Coordinate);
   overriding procedure Mouse_Entered
     (Object : not null access Desktop_Window;
      Action : Glfw.Input.Mouse.Enter_Action);
   overriding procedure Mouse_Scrolled
     (Object : not null access Desktop_Window;
      X, Y   : Glfw.Input.Mouse.Scroll_Offset);
   --  Draw the window when the window system asks for it. A resize by
   --  dragging runs inside the wait for events on Windows and macOS, so the
   --  loop draws nothing until the drag ends and the system stretches the
   --  last frame meanwhile; drawing here keeps the content at its size.
   overriding procedure Refresh (Object : not null access Desktop_Window);

   --  The guikit key for a GLFW key. The two enumerations name the keys alike
   --  ("A" / "Key_A", "Key_End" / "Key_End"); Enter is guikit's Return.
   function To_Key_Code (Key : Glfw.Input.Keys.Key) return Guikit.Input.Key_Code is
      use type Glfw.Input.Keys.Key;
      Name : constant String := Glfw.Input.Keys.Key'Image (Key);
   begin
      if Key = Glfw.Input.Keys.Enter or else Key = Glfw.Input.Keys.Numpad_Enter then
         return Guikit.Input.Key_Return;
      end if;
      begin
         return Guikit.Input.Key_Code'Value (Name);
      exception
         when Constraint_Error =>
            return Guikit.Input.Key_Code'Value ("KEY_" & Name);
      end;
   exception
      when Constraint_Error =>
         return Guikit.Input.Key_Unknown;
   end To_Key_Code;

   overriding procedure Character_Entered
     (Object : not null access Desktop_Window;
      Char   : Wide_Wide_Character)
   is
      Code : constant Natural := Wide_Wide_Character'Pos (Char);
   begin
      if Code >= Character'Pos (' ') then
         Object.Pending.Append
           (Input_Event'(Kind => Text_Input, Text => To_Unbounded_String (Guikit.Utf8.Encode (Code)), others => <>));
      end if;
   end Character_Entered;

   overriding procedure Key_Changed
     (Object   : not null access Desktop_Window;
      Key      : Glfw.Input.Keys.Key;
      Scancode : Glfw.Input.Keys.Scancode;
      Action   : Glfw.Input.Keys.Action;
      Mods     : Glfw.Input.Keys.Modifiers)
   is
      use type Glfw.Input.Keys.Action;
      use type Guikit.Input.Key_Code;
      pragma Unreferenced (Scancode);
      Code : constant Guikit.Input.Key_Code := To_Key_Code (Key);
   begin
      if Action = Glfw.Input.Keys.Release or else Code = Guikit.Input.Key_Unknown then
         return;
      end if;
      --  F11 shows the window over the whole screen, and again brings it back.
      if Code = Guikit.Input.Key_F11 and then not (Mods.Control or else Mods.Alt or else Mods.Super or else Mods.Shift)
      then
         if Action = Glfw.Input.Keys.Press then
            if Glfw.Windows.Full_Screen.Is_Full_Screen (Glfw.Windows.Window_Reference (Object)) then
               Glfw.Windows.Full_Screen.Leave (Glfw.Windows.Window_Reference (Object), Object.Windowed);
            else
               Glfw.Windows.Full_Screen.Enter (Glfw.Windows.Window_Reference (Object), Object.Windowed);
            end if;
         end if;
         return;
      end if;
      --  Ctrl+V pastes the system clipboard into the field that takes typing,
      --  as typed text: one line, its control characters dropped.
      if Code = Guikit.Input.Key_V and then Mods.Control and then not (Mods.Alt or else Mods.Super) then
         declare
            Pasted : constant String := Glfw.Windows.Clipboard.Get (Object);
            Line   : Unbounded_String;
         begin
            for C of Pasted loop
               exit when C in ASCII.LF | ASCII.CR;
               if Character'Pos (C) >= Character'Pos (' ') and then C /= ASCII.DEL then
                  Append (Line, C);
               end if;
            end loop;
            if Length (Line) > 0 then
               Object.Pending.Append (Input_Event'(Kind => Text_Input, Text => Line, others => <>));
            end if;
         end;
         return;
      end if;
      Object.Pending.Append
        (Input_Event'
           (Kind      => Key_Input,
            Key       => Code,
            Modifiers =>
              [Guikit.Input.Shift_Key   => Mods.Shift,
               Guikit.Input.Control_Key => Mods.Control,
               Guikit.Input.Alt_Key     => Mods.Alt,
               Guikit.Input.Meta_Key    => Mods.Super],
            others    => <>));
   end Key_Changed;

   overriding procedure Mouse_Button_Changed
     (Object : not null access Desktop_Window;
      Button : Glfw.Input.Mouse.Button;
      State  : Glfw.Input.Button_State;
      Mods   : Glfw.Input.Keys.Modifiers)
   is
      use type Glfw.Input.Mouse.Button;
      use type Glfw.Input.Button_State;
      use type Glfw.Seconds;
      Now : constant Glfw.Seconds := Glfw.Time;
   begin
      if Button = Glfw.Input.Mouse.Left_Button and then State = Glfw.Input.Pressed then
         if Object.Have_Press and then Now - Object.Last_Press < Click_Bounce then
            return;
         end if;
         declare
            Double : constant Boolean :=
              Object.Have_Press
              and then Now - Object.Last_Press < Double_Click_Time
              and then abs (Object.Mouse_X - Object.Press_X) <= Double_Click_Slop
              and then abs (Object.Mouse_Y - Object.Press_Y) <= Double_Click_Slop;
         begin
            Object.Pending.Append
              (Input_Event'
                 (Kind      => Click_Input,
                  X         => Object.Mouse_X,
                  Y         => Object.Mouse_Y,
                  Double    => Double,
                  Modifiers =>
                    [Guikit.Input.Shift_Key   => Mods.Shift,
                     Guikit.Input.Control_Key => Mods.Control,
                     Guikit.Input.Alt_Key     => Mods.Alt,
                     Guikit.Input.Meta_Key    => Mods.Super],
                  others    => <>));
            --  A double click's second press does not start another one.
            Object.Have_Press := not Double;
         end;
         Object.Last_Press := Now;
         --  A press takes a tooltip down and starts the wait again.
         Object.Moved_At := Now;
         Object.Press_X := Object.Mouse_X;
         Object.Press_Y := Object.Mouse_Y;
      end if;
   end Mouse_Button_Changed;

   --  A notch of the wheel is this many rows, as in files.
   Wheel_Rows : constant := 3.0;

   overriding procedure Mouse_Scrolled
     (Object : not null access Desktop_Window;
      X, Y   : Glfw.Input.Mouse.Scroll_Offset)
   is
      pragma Unreferenced (X);
      Whole : Integer;
   begin
      --  Turning the wheel away from the user moves towards the start.
      Object.Wheel_Rest := Object.Wheel_Rest - Long_Float (Y) * Wheel_Rows;
      Whole := Integer (Long_Float'Truncation (Object.Wheel_Rest));
      if Whole /= 0 then
         Object.Wheel_Rest := Object.Wheel_Rest - Long_Float (Whole);
         Object.Pending.Append
           (Input_Event'
              (Kind => Scroll_Input, X => Object.Mouse_X, Y => Object.Mouse_Y, Rows => Whole, others => <>));
      end if;
   end Mouse_Scrolled;

   overriding procedure Mouse_Position_Changed
     (Object : not null access Desktop_Window;
      X      : Glfw.Input.Mouse.Coordinate;
      Y      : Glfw.Input.Mouse.Coordinate) is
   begin
      Object.Mouse_X := Integer (X);
      Object.Mouse_Y := Integer (Y);
      Object.Mouse_Inside := True;
      if abs (Object.Mouse_X - Object.Rest_X) > Tooltip_Slop
        or else abs (Object.Mouse_Y - Object.Rest_Y) > Tooltip_Slop
      then
         Object.Rest_X := Object.Mouse_X;
         Object.Rest_Y := Object.Mouse_Y;
         Object.Moved_At := Glfw.Time;
      end if;
   end Mouse_Position_Changed;

   overriding procedure Mouse_Entered
     (Object : not null access Desktop_Window;
      Action : Glfw.Input.Mouse.Enter_Action)
   is
      use type Glfw.Input.Mouse.Enter_Action;
   begin
      Object.Mouse_Inside := Action = Glfw.Input.Mouse.Entering;
      Object.Moved_At := Glfw.Time;
   end Mouse_Entered;

   --  Tell the runtime where the pointer is and whether it has rested, and
   --  drop the cached frame when that changes what a frame shows: a button
   --  lit, a tooltip up.
   procedure Track_Pointer
     (Object  : not null access Desktop_Window;
      Runtime : in out Archive.GUI_Runtime.Runtime_State;
      Cache   : in out Render_Cache)
   is
      use type Glfw.Seconds;
      Changed : Boolean;
   begin
      Archive.GUI_Runtime.Pointer_Moved
        (Runtime,
         (if Object.Mouse_Inside then Object.Mouse_X else -1),
         (if Object.Mouse_Inside then Object.Mouse_Y else -1),
         Rested  => Object.Mouse_Inside and then Glfw.Time - Object.Moved_At >= Tooltip_Rest,
         Changed => Changed);
      if Changed then
         Cache.Frame_Valid := False;
      end if;
   end Track_Pointer;

   --  Hand the window's queued input to the runtime, in arrival order.
   procedure Drain_Input
     (Handle  : not null access Desktop_Window;
      Runtime : in out Archive.GUI_Runtime.Runtime_State)
   is
      use type Guikit.Input.Key_Code;
      Events : constant Input_Event_Vectors.Vector := Handle.Pending;
      Mirrored : constant Boolean := Guikit.Mirroring.Mirrored_Layout;
      Width    : Glfw.Size := 0;
      Height   : Glfw.Size := 0;
   begin
      Handle.Pending.Clear;
      Handle.Get_Size (Width, Height);
      for Event of Events loop
         case Event.Kind is
            when Key_Input =>
               --  A mirrored window's left is the reading order's end: the
               --  arrows move the selection the way they point, but a caret
               --  in a field keeps the text's own order.
               Archive.GUI_Runtime.Key_Pressed
                 (Runtime,
                  (if Mirrored and then not Archive.GUI_Runtime.Editing_Text (Runtime)
                     and then Event.Key in Guikit.Input.Key_Left | Guikit.Input.Key_Right
                   then (if Event.Key = Guikit.Input.Key_Left then Guikit.Input.Key_Right
                         else Guikit.Input.Key_Left)
                   else Event.Key),
                  Event.Modifiers);
            when Text_Input =>
               Archive.GUI_Runtime.Text_Typed (Runtime, To_String (Event.Text));
            when Click_Input =>
               --  The frame is laid out left to right and mirrored only
               --  when presented, so the pointer is reflected back.
               Archive.GUI_Runtime.Clicked
                 (Runtime,
                  (if Mirrored and then Event.X in 0 .. Integer (Width)
                   then Guikit.Mirroring.Mirror_X (Event.X, Natural (Width)) else Event.X),
                  Event.Y, Event.Double, Event.Modifiers);
            when Scroll_Input =>
               Archive.GUI_Runtime.Scrolled
                 (Runtime,
                  (if Mirrored and then Event.X in 0 .. Integer (Width)
                   then Guikit.Mirroring.Mirror_X (Event.X, Natural (Width)) else Event.X),
                  Event.Y, Event.Rows);
         end case;
      end loop;
      --  The list keeps what the keyboard is at in view, whatever moved it.
      Archive.GUI_Runtime.Follow_Focus (Runtime);
      --  A copy the model made is the system clipboard's too.
      if Archive.GUI_Runtime.Copy_Count (Runtime) /= Handle.Copies_Seen then
         Handle.Copies_Seen := Archive.GUI_Runtime.Copy_Count (Runtime);
         Glfw.Windows.Clipboard.Set (Handle, Archive.GUI_Runtime.Last_Copy_Text (Runtime));
      end if;
   end Drain_Input;

   procedure Free_Window is new Ada.Unchecked_Deallocation
     (Object => Desktop_Window,
      Name   => Window_Access);

   function As_Window (Handle : Window_Access) return Glfw.Windows.Window_Reference is
   begin
      return Glfw.Windows.Window_Reference (Handle);
   end As_Window;

   function Safe_Environment_Value (Name : String) return String is
   begin
      if Ada.Environment_Variables.Exists (Name) then
         return Ada.Environment_Variables.Value (Name);
      end if;
      return "";
   exception
      when others =>
         return "";
   end Safe_Environment_Value;

   function Live_Display_Available return Boolean is
      Display         : constant String := Safe_Environment_Value ("DISPLAY");
      Wayland_Display : constant String := Safe_Environment_Value ("WAYLAND_DISPLAY");
      Comspec         : constant String := Safe_Environment_Value ("COMSPEC");
   begin
      return Display /= "" or else Wayland_Display /= "" or else Comspec /= "";
   end Live_Display_Available;

   --  Whether GLFW finds a Vulkan loader, asked once per process: each ask
   --  starts and stops GLFW, which is slow, and two asks under a virtual
   --  display could disagree, so the capabilities and the live smoke plan
   --  built from them (Default_Live_Smoke_Plan) could contradict each other.
   protected Vulkan_Probe is
      procedure Get (Known : out Boolean; Supported : out Boolean);
      procedure Set (Supported : Boolean);
   private
      Probed : Boolean := False;
      Answer : Boolean := False;
   end Vulkan_Probe;

   protected body Vulkan_Probe is
      procedure Get (Known : out Boolean; Supported : out Boolean) is
      begin
         Known := Probed;
         Supported := Answer;
      end Get;

      procedure Set (Supported : Boolean) is
      begin
         --  The first answer stays: a task that probed at the same time does
         --  not replace it.
         if not Probed then
            Probed := True;
            Answer := Supported;
         end if;
      end Set;
   end Vulkan_Probe;

   --  Start GLFW, ask whether Vulkan is supported, and stop it again.
   function Probe_Vulkan return Boolean is
      Initialized : Boolean := False;
   begin
      Glfw.Init;
      Initialized := True;
      declare
         Supported : constant Boolean := Glfw.Windows.Vulkan.Supported;
      begin
         Glfw.Shutdown;
         return Supported;
      end;
   exception
      when others =>
         if Initialized then
            Glfw.Shutdown;
         end if;
         return False;
   end Probe_Vulkan;

   function Vulkan_Runtime_Available return Boolean is
      Known, Supported : Boolean;
   begin
      Vulkan_Probe.Get (Known, Supported);
      if not Known then
         --  Probed outside the protected object: starting GLFW may block.
         Vulkan_Probe.Set (Probe_Vulkan);
         Vulkan_Probe.Get (Known, Supported);
      end if;
      return Supported;
   end Vulkan_Runtime_Available;

   function Runtime_Capabilities return Desktop_Capabilities is
      Display : constant Boolean := Live_Display_Available;
      Vulkan  : constant Boolean := Vulkan_Runtime_Available;
   begin
      return
        (Display_Available       => Display,
         Vulkan_Available        => Vulkan,
         Headless_Rendering      => True,
         Live_Window_Smoke_Ready => Display and then Vulkan,
         Event_Loop_Model        => True,
         Resize_Runtime_Model    => True,
         Vulkan_Presentation     => True);
   end Runtime_Capabilities;

   function Default_Live_Smoke_Plan return Live_Smoke_Plan is
      Caps : constant Desktop_Capabilities := Runtime_Capabilities;
   begin
      return
        (Can_Run          => Caps.Live_Window_Smoke_Ready,
         Needs_Display    => True,
         Needs_Vulkan     => True,
         Width            => 1024,
         Height           => 768,
         Frame_Count      => 2,
         Input_Poll_Count => 2,
         Resize_Width     => 800,
         Resize_Height    => 600,
         Reason_Key       => To_Unbounded_String
           ((if Caps.Live_Window_Smoke_Ready then "runtime.live.ready"
             elsif not Caps.Display_Available then "runtime.live.no_display"
             elsif not Caps.Vulkan_Available then "runtime.live.no_vulkan"
             else "runtime.live.unavailable")));
   end Default_Live_Smoke_Plan;

   procedure Render_Once
     (Runtime : in out Archive.GUI_Runtime.Runtime_State;
      Window  : not null access Glfw.Windows.Window;
      Vulkan  : in out Guikit.Vulkan.Vulkan_Renderer;
      Cache   : in out Render_Cache;
      Force   : Boolean;
      Status  : out Guikit.Vulkan.Vulkan_Status)
   is
      Width   : Glfw.Size := 0;
      Height  : Glfw.Size := 0;
      Rebuilt : Boolean := False;
   begin
      Glfw.Windows.Get_Framebuffer_Size (Window, Width, Height);
      if Width = 0 or else Height = 0 then
         Status := Guikit.Vulkan.Vulkan_Present_Skipped;
         return;
      end if;

      --  Pump the async open worker every frame. A dequeued event with no model
      --  change (Event_Seen without Applied) still needs a rebuild, so signal it
      --  explicitly; an applied change is also caught by the revision check below.
      declare
         Drain : constant Archive.Operations.Opening.Drain_Result :=
           Archive.GUI_Runtime.Drain_Operations (Runtime);
      begin
         if Drain.Applied or else Drain.Event_Seen then
            Cache.Frame_Valid := False;
         end if;
      end;

      --  Any model mutation -- the async worker above, or (once wired) keyboard
      --  and mouse input -- bumps the model revision via Touch, so a changed
      --  revision invalidates the cached frame automatically, with no per-site
      --  signalling to remember.
      if Archive.GUI_Runtime.Revision (Runtime) /= Cache.Cached_Revision then
         Cache.Frame_Valid := False;
      end if;

      if not Cache.Frame_Valid
        or else Cache.Last_Width /= Natural (Width)
        or else Cache.Last_Height /= Natural (Height)
      then
         Rebuilt := True;
      end if;

      --  A change opens the grace window; we keep presenting through it so input
      --  stays paced to the compositor's frame clock.
      if Rebuilt then
         Cache.Present_Grace := Present_Grace_Frames;
      end if;

      --  Present gate: an unchanged, out-of-grace frame is already on screen, so
      --  skip the whole resize/build/submit/present path. Force keeps the smoke
      --  presenting every frame so its present counts are unchanged.
      if Cache.Presented_Once
        and then not Rebuilt
        and then Cache.Present_Grace = 0
        and then not Force
      then
         Status := Guikit.Vulkan.Vulkan_Present_Skipped;
         return;
      end if;

      Archive.GUI_Runtime.Resize (Runtime, Natural (Width), Natural (Height));
      Glfw.Windows.Set_Title
        (Window, To_String (Archive.GUI_Runtime.Snapshot (Runtime).Title));
      Guikit.Vulkan.Ensure_Ready
        (Renderer => Vulkan,
         Window   => Window,
         Width    => Natural (Width),
         Height   => Natural (Height));

      Cache.Cached_Frame := Archive.GUI_Runtime.Render_Frame (Runtime);
      --  A right-to-left interface is drawn left to right, then mirrored
      --  once here, as files does (Guikit.Mirroring).
      if Guikit.Mirroring.Mirrored_Layout then
         Archive.GUI_Frame.Mirror (Cache.Cached_Frame, Natural (Width));
      end if;
      --  What the frame shows, for the screen reader, as shown (mirrored).
      Guikit.Accessibility.Session.Publish (Window_Id, Cache.Cached_Frame.Accessibility);
      Cache.Last_Width := Natural (Width);
      Cache.Last_Height := Natural (Height);
      Cache.Cached_Revision := Archive.GUI_Runtime.Revision (Runtime);
      Cache.Frame_Valid := True;

      Ensure_Text_Ready (Archive.GUI_Runtime.Font_Setting (Runtime));

      declare
         Glyphs : constant Guikit.Draw.Text_Render_Result :=
           (if Text_Ready
            then Guikit.Text.Build_Glyphs
                   (Text_Renderer,
                    Cache.Cached_Frame.Text,
                    Cache.Cached_Frame.Overlay_Text)
            else Unrendered_Text);
         Batch : constant Guikit.Vulkan.Submission_Batch :=
           Archive.GUI_Frame.To_Submission (Cache.Cached_Frame, Glyphs);
      begin
         Status := Guikit.Vulkan.Present_Frame
           (Renderer => Vulkan,
            Batch    => Batch,
            Width    => Natural (Width),
            Height   => Natural (Height));
         --  Logs a slow start, and a first picture that comes back empty.
         Guikit.Startup_Report.Frame (Vulkan, Status);
      end;
      Cache.Presented_Once := True;

      --  Burn down one frame of the grace window; it is refilled above on any
      --  change, so it only reaches zero after a genuine idle gap.
      if Cache.Present_Grace > 0 then
         Cache.Present_Grace := Cache.Present_Grace - 1;
      end if;
   end Render_Once;

   --  ARCHIVE_LIVE_SMOKE_HOLD=<seconds> keeps the smoke's last frame on screen
   --  that long, so a person or a screenshot tool can look at it.
   procedure Hold_For_Inspection is
      Value   : constant String := Safe_Environment_Value ("ARCHIVE_LIVE_SMOKE_HOLD");
      Seconds : Natural := 0;
   begin
      begin
         Seconds := (if Value = "" then 0 else Natural'Min (Natural'Value (Value), 600));
      exception
         when Constraint_Error =>
            Seconds := 0;
      end;
      for Tick in 1 .. Seconds * 10 loop
         Guikit.Vulkan.Poll_Events;
         delay 0.1;
      end loop;
   end Hold_For_Inspection;

   function Live_Smoke (Plan : Live_Smoke_Plan := Default_Live_Smoke_Plan) return Live_Smoke_Result is
      Result      : Live_Smoke_Result;
      Initialized : Boolean := False;
      Handle      : Window_Access := null;
      Runtime     : Archive.GUI_Runtime.Runtime_State;
      Vulkan      : Guikit.Vulkan.Vulkan_Renderer;
      Smoke_Cache : Render_Cache;
   begin
      Result.Skipped_By_Plan := not Plan.Can_Run;
      if not Plan.Can_Run then
         Result.Error_Key := Plan.Reason_Key;
         return Result;
      end if;

      Result.Attempted := True;
      Glfw.Init;
      Initialized := True;
      --  Hidden, unless someone asked to look at it.
      Guikit.Vulkan.Configure_Window_Hints
        (Resizable => True, Visible => Safe_Environment_Value ("ARCHIVE_LIVE_SMOKE_HOLD") /= "");
      Handle := new Desktop_Window;
      Glfw.Windows.Init
        (Object => As_Window (Handle),
         Width  => Glfw.Size (Plan.Width),
         Height => Glfw.Size (Plan.Height),
         Title  => Archive.Localization.Text ("application.title"));
      Archive.Window_Icon.Set (As_Window (Handle));
      Result.Window_Created := True;
      Archive.GUI_Runtime.Initialize (Runtime, Width => Plan.Width, Height => Plan.Height);
      Result.Runtime_Validated := Archive.GUI_Runtime.Validate (Runtime).Ready;

      for Poll_Index in 1 .. Plan.Input_Poll_Count loop
         Guikit.Vulkan.Poll_Events;
         Result.Input_Polled := True;
      end loop;

      for Frame_Index in 1 .. Plan.Frame_Count loop
         if Frame_Index = 2 and then Plan.Resize_Width > 0 and then Plan.Resize_Height > 0 then
            Glfw.Windows.Set_Size
              (As_Window (Handle),
               Glfw.Size (Plan.Resize_Width),
               Glfw.Size (Plan.Resize_Height));
            Archive.GUI_Runtime.Resize (Runtime, Plan.Resize_Width, Plan.Resize_Height);
            Result.Resize_Applied := True;
         end if;
         Render_Once (Runtime, As_Window (Handle), Vulkan, Smoke_Cache,
                      Force => True, Status => Result.Last_Status);
         Result.Frames_Attempted := Result.Frames_Attempted + 1;
         if Result.Last_Status = Guikit.Vulkan.Vulkan_Presented then
            Result.Frames_Presented := Result.Frames_Presented + 1;
         end if;
      end loop;

      --  Drive the window's own input queue: click Open archive, type a path,
      --  and render the dialog that should now hold it.
      declare
         Typed : constant String := "/tmp/example.zip";
         Shell : constant Archive.UI.Shell_Snapshot := Archive.GUI_Runtime.Snapshot (Runtime);
      begin
         for Button of Archive.GUI_Frame.Toolbar_Buttons (Shell, Shell.Layout.Content_W + Shell.Layout.Preview_W) loop
            if Button.Command = Archive.Commands.Open_Archive_Command then
               Handle.Pending.Append
                 (Input_Event'
                    (Kind => Click_Input, X => Button.X + Button.Width / 2, Y => Button.Y + Button.Height / 2,
                     others => <>));
            end if;
         end loop;
         Handle.Pending.Append
           (Input_Event'(Kind => Text_Input, Text => To_Unbounded_String (Typed), others => <>));
         Drain_Input (Handle, Runtime);
         Render_Once (Runtime, As_Window (Handle), Vulkan, Smoke_Cache, Force => True, Status => Result.Last_Status);
         Result.Frames_Attempted := Result.Frames_Attempted + 1;
         if Result.Last_Status = Guikit.Vulkan.Vulkan_Presented then
            Result.Frames_Presented := Result.Frames_Presented + 1;
         end if;
         declare
            After : constant Archive.UI.Shell_Snapshot := Archive.GUI_Runtime.Snapshot (Runtime);
         begin
            Result.Input_Driven := After.Dialog.Takes_Path and then To_String (After.Dialog.Text) = Typed;
         end;
         Hold_For_Inspection;

         --  Close the dialog and open the toolbar's overflow menu.
         Handle.Pending.Append
           (Input_Event'(Kind => Key_Input, Key => Guikit.Input.Key_Escape, others => <>));
         declare
            Now_Shell : constant Archive.UI.Shell_Snapshot := Archive.GUI_Runtime.Snapshot (Runtime);
         begin
            for Button of Archive.GUI_Frame.Toolbar_Buttons
              (Now_Shell, Now_Shell.Layout.Content_W + Now_Shell.Layout.Preview_W)
            loop
               if Button.More then
                  Handle.Pending.Append
                    (Input_Event'
                       (Kind => Click_Input, X => Button.X + Button.Width / 2, Y => Button.Y + Button.Height / 2,
                        others => <>));
               end if;
            end loop;
         end;
         Drain_Input (Handle, Runtime);
         Render_Once (Runtime, As_Window (Handle), Vulkan, Smoke_Cache, Force => True, Status => Result.Last_Status);
         Result.Frames_Attempted := Result.Frames_Attempted + 1;
         if Result.Last_Status = Guikit.Vulkan.Vulkan_Presented then
            Result.Frames_Presented := Result.Frames_Presented + 1;
         end if;
         Result.Input_Driven :=
           Result.Input_Driven
           and then Archive.Model.Toolbar_Overflow_Open (Archive.GUI_Runtime.Model (Runtime));
         Hold_For_Inspection;
      end;

      Result.Frame_Rendered := Result.Frames_Attempted > 0;
      Guikit.Vulkan.Shutdown (Vulkan);
      Glfw.Windows.Destroy (As_Window (Handle));
      Free_Window (Handle);
      Glfw.Shutdown;
      Result.Closed_Cleanly := True;
      Result.Skipped_By_Plan := False;
      return Result;
   exception
      when others =>
         Result.Error_Key := To_Unbounded_String ("runtime.live.failed");
         if Handle /= null then
            if Glfw.Windows.Initialized (As_Window (Handle)) then
               Glfw.Windows.Destroy (As_Window (Handle));
            end if;
            Free_Window (Handle);
         end if;
         Guikit.Vulkan.Shutdown (Vulkan);
         if Initialized then
            Glfw.Shutdown;
         end if;
         return Result;
   end Live_Smoke;

   function Live_Smoke_Report return String is
      Caps   : constant Desktop_Capabilities := Runtime_Capabilities;
      Plan   : constant Live_Smoke_Plan := Default_Live_Smoke_Plan;
      Result : constant Live_Smoke_Result := Live_Smoke (Plan);
   begin
      return "archive live runtime: display=" & Boolean'Image (Caps.Display_Available)
        & " vulkan=" & Boolean'Image (Caps.Vulkan_Available)
        & " smoke_ready=" & Boolean'Image (Caps.Live_Window_Smoke_Ready)
        & " attempted=" & Boolean'Image (Result.Attempted)
        & " window=" & Boolean'Image (Result.Window_Created)
        & " frames=" & Natural'Image (Result.Frames_Attempted)
        & " presented=" & Natural'Image (Result.Frames_Presented)
        & " input_polled=" & Boolean'Image (Result.Input_Polled)
        & " resized=" & Boolean'Image (Result.Resize_Applied)
        & " runtime_validated=" & Boolean'Image (Result.Runtime_Validated)
        & " closed=" & Boolean'Image (Result.Closed_Cleanly)
        & " input=" & Boolean'Image (Result.Input_Driven)
        & " status=" & Guikit.Vulkan.Vulkan_Status'Image (Result.Last_Status)
        & " reason=" & To_String (Result.Error_Key);
   end Live_Smoke_Report;

   --  The screen reader's side of one pass of the event loop: answer its
   --  queries, say whether the window has the keyboard, and carry out each
   --  request as the click on its node would be, in the frame last shown.
   procedure Serve_Screen_Reader
     (Handle  : Window_Access;
      Runtime : in out Archive.GUI_Runtime.Runtime_State;
      Cache   : Render_Cache)
   is
      Window : Guikit.Accessibility.Window_Id;
      Item   : A11y.Hosts.Request;
   begin
      Guikit.Accessibility.Session.Service;
      Guikit.Accessibility.Session.Set_Active
        (if Glfw.Windows.Focused (As_Window (Handle)) then Window_Id else Guikit.Accessibility.No_Window);
      while Guikit.Accessibility.Session.Next_Request (Window, Item) loop
         Archive.GUI_Runtime.Accessibility_Request
           (Runtime, Item, Cache.Cached_Frame.Accessibility, Guikit.Mirroring.Mirrored_Layout);
      end loop;
   end Serve_Screen_Reader;

   overriding procedure Refresh (Object : not null access Desktop_Window) is
      Status : Guikit.Vulkan.Vulkan_Status;
   begin
      if not Object.Waiting
        or else Object.Live_Runtime = null
        or else Object.Live_Vulkan = null
        or else Object.Live_Cache = null
      then
         return;
      end if;
      --  Not re-entered: drawing may itself pump the window system.
      Object.Waiting := False;
      Render_Once
        (Object.Live_Runtime.all, Glfw.Windows.Window (Object.all)'Access,
         Object.Live_Vulkan.all, Object.Live_Cache.all,
         Force => False, Status => Status);
      Object.Waiting := True;
   exception
      when others =>
         Object.Waiting := True;
   end Refresh;

   procedure Run (Initial_Path : String := "") is
      Handle      : Window_Access := null;
      Runtime     : aliased Archive.GUI_Runtime.Runtime_State;
      Vulkan      : aliased Guikit.Vulkan.Vulkan_Renderer;
      Status      : Guikit.Vulkan.Vulkan_Status := Guikit.Vulkan.Vulkan_Not_Initialized;
      Initialized : Boolean := False;
      Cache       : aliased Render_Cache;
   begin
      Glfw.Init;
      Initialized := True;
      Guikit.Mirroring.Set_Mirrored_Layout (Archive.Localization.Layout_Is_Right_To_Left);
      Guikit.Vulkan.Configure_Window_Hints (Resizable => True, Visible => True);
      Handle := new Desktop_Window;
      Glfw.Windows.Init
        (Object => As_Window (Handle),
         Width  => 1024,
         Height => 768,
         Title  => Archive.Localization.Text ("application.title"));
      Archive.Window_Icon.Set (As_Window (Handle));
      Glfw.Windows.Show (As_Window (Handle));
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Char);
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Key);
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Mouse_Button);
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Mouse_Position);
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Mouse_Enter);
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Mouse_Scroll);
      Glfw.Windows.Enable_Callback (As_Window (Handle), Glfw.Windows.Callbacks.Refresh);
      Archive.GUI_Runtime.Initialize (Runtime, Width => 1024, Height => 768);
      if Initial_Path /= "" then
         Archive.GUI_Runtime.Start_Open_Archive (Runtime, Initial_Path);
      end if;
      --  The screen reader's session, answered at the window itself where
      --  the host looks there; the first frame's tree registers archive.
      Guikit.Accessibility.Session.Start;
      Guikit.Accessibility.Session.Attach_Window (Window_Id, Glfw.Windows.Native.Handle (As_Window (Handle)));

      while not Glfw.Windows.Should_Close (As_Window (Handle)) loop
         Serve_Screen_Reader (Handle, Runtime, Cache);
         Drain_Input (Handle, Runtime);
         Track_Pointer (Handle, Runtime, Cache);
         Render_Once (Runtime, As_Window (Handle), Vulkan, Cache,
                      Force => False, Status => Status);
         --  Wait a frame's worth so input stays prompt and a running archive-open
         --  (which signals internally, not through a window event) keeps ticking.
         --  The Render_Cache skips presenting unchanged frames, so this does not
         --  cost idle CPU.
         Handle.Live_Runtime := Runtime'Unchecked_Access;
         Handle.Live_Vulkan := Vulkan'Unchecked_Access;
         Handle.Live_Cache := Cache'Unchecked_Access;
         Handle.Waiting := True;
         Guikit.Vulkan.Wait_For_Events (Event_Wait_Timeout);
         Handle.Waiting := False;
      end loop;

      Guikit.Accessibility.Session.Forget (Window_Id);
      Guikit.Accessibility.Session.Stop;
      Guikit.Vulkan.Shutdown (Vulkan);
      Glfw.Windows.Destroy (As_Window (Handle));
      Free_Window (Handle);
      Glfw.Shutdown;
   exception
      when Error : others =>
         --  The cause goes to the log with its traceback: Desktop_Error,
         --  raised on below, no longer carries it.
         Guikit.Error_Log.Write_Exception (Error, Archive.Localization.Text ("log.window_failed"));
         Guikit.Accessibility.Session.Stop;
         if Handle /= null then
            if Glfw.Windows.Initialized (As_Window (Handle)) then
               Glfw.Windows.Destroy (As_Window (Handle));
            end if;
            Free_Window (Handle);
         end if;
         Guikit.Vulkan.Shutdown (Vulkan);
         if Initialized then
            Glfw.Shutdown;
         end if;
         raise Desktop_Error with "runtime.live.failed";
   end Run;
end Archive.Application.Windows;
