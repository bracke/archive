with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Strings.Unbounded;

package body Archive.Fonts is

   --  Every host keeps its fonts somewhere else under some other name, so these
   --  are searches rather than paths. A list of Linux paths alone would leave
   --  macOS and Windows unable to draw a character.
   Mono_Candidates : constant array (Positive range <>) of access constant String :=
     [new String'("/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf"),
      new String'("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"),
      new String'("/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf"),
      new String'("/usr/share/fonts/TTF/DejaVuSansMono.ttf"),
      new String'("/System/Library/Fonts/Menlo.ttc"),
      new String'("/System/Library/Fonts/Monaco.ttf"),
      new String'("C:\Windows\Fonts\consola.ttf"),
      new String'("C:\Windows\Fonts\cour.ttf")];

   Fallback_Candidates : constant array (Positive range <>) of access constant String :=
     [new String'("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"),
      new String'("/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"),
      new String'("/usr/share/fonts/TTF/DejaVuSans.ttf"),
      new String'("/System/Library/Fonts/Supplemental/Arial.ttf"),
      new String'("/System/Library/Fonts/Helvetica.ttc"),
      new String'("C:\Windows\Fonts\segoeui.ttf"),
      new String'("C:\Windows\Fonts\arial.ttf"),

      --  Colour emoji, and last on purpose. The chain is resolved by asking each
      --  font whether it maps a codepoint and taking the first that says yes, and
      --  an emoji font maps far more than emoji -- arrows, stars, the check mark.
      --  Ahead of the text fonts it would capture characters they draw perfectly
      --  well.
      --
      --  Only the layered kind is listed. Textrender draws a COLR/CPAL glyph from
      --  outlines and a palette, needing nothing from the caller; the bitmap kinds
      --  (Noto Color Emoji, Apple Color Emoji) hold PNGs and want a decoder, which
      --  this application does not carry.
      new String'("C:\Windows\Fonts\seguiemj.ttf"),
      new String'("/usr/share/fonts/truetype/twemoji/TwemojiMozilla.ttf"),
      new String'("/usr/share/fonts/TTF/TwemojiMozilla.ttf")];

   function Exists (Path : String) return Boolean is
      use type Ada.Directories.File_Kind;
   begin
      return Path /= ""
        and then Ada.Directories.Exists (Path)
        and then Ada.Directories.Kind (Path) = Ada.Directories.Ordinary_File;
   exception
      when others =>
         return False;
   end Exists;

   --  A font the user installed for themselves, which is where one lands on a
   --  machine without root.
   function User_Font (Leaf : String) return String is
   begin
      if not Ada.Environment_Variables.Exists ("HOME") then
         return "";
      end if;

      return Ada.Environment_Variables.Value ("HOME")
        & "/.local/share/fonts/" & Leaf;
   exception
      when others =>
         return "";
   end User_Font;

   function Primary return String is
   begin
      for Candidate of Mono_Candidates loop
         if Exists (Candidate.all) then
            return Candidate.all;
         end if;
      end loop;

      return "";
   end Primary;

   function Fallbacks return Guikit.Text.Font_Path_Vectors.Vector is
      Result : Guikit.Text.Font_Path_Vectors.Vector;
   begin
      for Candidate of Fallback_Candidates loop
         if Exists (Candidate.all) and then Candidate.all /= Primary then
            Result.Append (Candidate.all);
         end if;
      end loop;

      if Exists (User_Font ("TwemojiMozilla.ttf")) then
         Result.Append (User_Font ("TwemojiMozilla.ttf"));
      end if;

      return Result;
   end Fallbacks;

   protected Chosen is
      procedure Look_Up (Path : String; Usable : out Boolean; Known : out Boolean);
      procedure Keep (Path : String; Usable : Boolean);
      procedure Families (List : out Guikit.Fonts.Font_Family_Vectors.Vector; Known : out Boolean);
      procedure Keep_Families (List : Guikit.Fonts.Font_Family_Vectors.Vector);
   private
      Last         : Ada.Strings.Unbounded.Unbounded_String;
      Last_Usable  : Boolean := False;
      Has_Last     : Boolean := False;
      Listed       : Guikit.Fonts.Font_Family_Vectors.Vector;
      Listed_Known : Boolean := False;
   end Chosen;

   protected body Chosen is
      procedure Look_Up (Path : String; Usable : out Boolean; Known : out Boolean) is
      begin
         Known := Has_Last and then Ada.Strings.Unbounded.To_String (Last) = Path;
         Usable := Known and then Last_Usable;
      end Look_Up;

      procedure Keep (Path : String; Usable : Boolean) is
      begin
         Last := Ada.Strings.Unbounded.To_Unbounded_String (Path);
         Last_Usable := Usable;
         Has_Last := True;
      end Keep;

      procedure Families (List : out Guikit.Fonts.Font_Family_Vectors.Vector; Known : out Boolean) is
      begin
         List := Listed;
         Known := Listed_Known;
      end Families;

      procedure Keep_Families (List : Guikit.Fonts.Font_Family_Vectors.Vector) is
      begin
         Listed := List;
         Listed_Known := True;
      end Keep_Families;
   end Chosen;

   function Primary_For (Chosen_Path : String) return String is
      Usable, Known : Boolean;
   begin
      if Chosen_Path = "" then
         return Primary;
      end if;
      Chosen.Look_Up (Chosen_Path, Usable, Known);
      if not Known then
         Usable := Guikit.Fonts.Is_Loadable_Font (Chosen_Path);
         Chosen.Keep (Chosen_Path, Usable);
      end if;
      return (if Usable then Chosen_Path else Primary);
   end Primary_For;

   function Monospace_Families return Guikit.Fonts.Font_Family_Vectors.Vector is
      List  : Guikit.Fonts.Font_Family_Vectors.Vector;
      Known : Boolean;
   begin
      Chosen.Families (List, Known);
      if not Known then
         List := Guikit.Fonts.Monospace_Families;
         Chosen.Keep_Families (List);
      end if;
      return List;
   end Monospace_Families;

end Archive.Fonts;
