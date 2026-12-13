with Glfw.Windows;

--  archive's window icon, drawn from the SVG the packages install. Where the
--  window system takes the icon from elsewhere (Wayland and the Linux menu
--  entry, macOS and the .app, Windows and archive.exe's own resource) GLFW
--  ignores it; X11 shows it.
package Archive.Window_Icon is

   --  Give Window archive's icon, if its drawing is found and draws.
   --
   --  @param Window GLFW window receiving the icon.
   procedure Set (Window : not null access Glfw.Windows.Window);

end Archive.Window_Icon;
