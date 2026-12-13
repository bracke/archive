with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Strings;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;

with Hostkit.Desktop_Entries;
with Hostkit.Environment;
with Hostkit.Fs;
with Hostkit.Host;
with Hostkit.Resources;

with Humanize.Catalogs;
with I18N.Data_Store;
with I18N.Locales;
with Messages.Arguments;
with Messages.Result;
with Messages.Runtime;

package body Archive.Localization is
   use Ada.Strings.Unbounded;
   use type Messages.Result.Render_Status;
   use type Messages.Runtime.Load_Status;
   use type Messages.Runtime.Resolve_Status;

   package String_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Natural,
      Element_Type => Unbounded_String);

   --  Rendered text by locale and key: a render depends only on the catalogs
   --  loaded, so loading another empties it, as does passing Max_Cached_Texts
   --  (a caller with ever-new keys). Text is asked for every label of every
   --  frame.
   package Text_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type        => String,
      Element_Type    => String,
      Hash            => Ada.Strings.Hash,
      Equivalent_Keys => "=");

   Max_Cached_Texts : constant := 16_384;

   Runtime         : aliased Messages.Runtime.Instance;
   Initialized     : Boolean := False;
   Available       : Boolean := False;
   Humanize_Loaded : Boolean := False;
   Loaded_Locales  : String_Vectors.Vector;
   Text_Cache      : Text_Maps.Map;

   --  The three locales, each worked out on first use.
   type Locale_Category is (Message_Category, Time_Category, Number_Category);
   type Locale_Memo is record
      Valid : Boolean := False;
      Value : Unbounded_String;
   end record;
   Memos : array (Locale_Category) of Locale_Memo;

   function Lower (Text : String) return String renames Ada.Characters.Handling.To_Lower;

   function Effective (Locale : String) return String is
     (if Locale'Length = 0 then System_Locale else Normalize_Locale (Locale));

   --  The glibc modifiers that name a script, and the subtag each names.
   function Script_Of_Modifier (Modifier : String) return String is
     (if Modifier = "latin" then "Latn"
      elsif Modifier = "cyrillic" then "Cyrl"
      elsif Modifier = "devanagari" then "Deva"
      else "");

   function Normalize_Locale (Value : String) return String is
      Raw      : constant String := Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both);
      Last     : Natural := Raw'Last;
      Modifier : Unbounded_String;
   begin
      --  A small identifier, also part of a catalog's path: never a path.
      if Raw'Length = 0 or else Raw'Length > 64 then
         return "en";
      end if;
      for Index in Raw'Range loop
         if Raw (Index) in '.' | '@' then
            Last := Index - 1;
            exit;
         end if;
      end loop;
      for At_Sign in Raw'Range loop
         if Raw (At_Sign) = '@' then
            declare
               Stop : constant Natural := Ada.Strings.Fixed.Index (Raw (At_Sign .. Raw'Last), ".");
            begin
               Modifier := To_Unbounded_String
                 (Lower (Raw (At_Sign + 1 .. (if Stop = 0 then Raw'Last else Stop - 1))));
            end;
            exit;
         end if;
      end loop;

      declare
         Base : constant String := Raw (Raw'First .. Last);
      begin
         if Base = "" or else Base = "C" or else Base = "POSIX"
           or else Base (Base'First) in '_' | '-' or else Base (Base'Last) in '_' | '-'
           or else (for some C of Base => C not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-')
         then
            return "en";
         end if;
         declare
            --  i18n's canonical form: hyphens, BCP 47 casing, CLDR's aliases.
            Canonical : constant String := I18N.Locales.Canonicalize (Base);
            Dash      : constant Natural := Ada.Strings.Fixed.Index (Canonical, "-");
            Language  : constant Natural := (if Dash = 0 then Canonical'Last else Dash - 1);
            Rest      : constant String := Canonical (Language + 1 .. Canonical'Last);
            Has_Script : constant Boolean :=
              Rest'Length >= 5
              and then (Rest'Length = 5 or else Rest (Rest'First + 5) = '-')
              and then (for all C of Rest (Rest'First + 1 .. Rest'First + 4) => C in 'A' .. 'Z' | 'a' .. 'z');
            Script    : constant String := Script_Of_Modifier (To_String (Modifier));
         begin
            return Canonical (Canonical'First .. Language)
              & (if Has_Script or else Script = "" then "" else "-" & Script)
              & Rest
              & (if To_String (Modifier) = "valencia" then "-valencia" else "");
         end;
      end;
   end Normalize_Locale;

   --  A variable's locale, normalized, or "" when it is unset or blank.
   function Variable_Locale (Name : String) return String is
      Value : constant String :=
        Ada.Strings.Fixed.Trim (Hostkit.Environment.Value (Name, Default => ""), Ada.Strings.Both);
   begin
      return (if Value = "" then "" else Normalize_Locale (Value));
   end Variable_Locale;

   --  Whether a variable holds the portable locale (C, POSIX), which says
   --  nothing about how dates and numbers are written.
   function Is_Portable (Name : String) return Boolean is
      Value : constant String :=
        Ada.Strings.Fixed.Trim (Hostkit.Environment.Value (Name, Default => ""), Ada.Strings.Both);
      Stop  : constant Natural := Ada.Strings.Fixed.Index (Value, ".");
      Base  : constant String := (if Stop = 0 then Value else Value (Value'First .. Stop - 1));
   begin
      return Base = "C" or else Base = "POSIX";
   end Is_Portable;

   function Native_Locale return String is
      Raw : constant String := Hostkit.Host.Native_Locale;
   begin
      return (if Raw = "" then "" else Normalize_Locale (Raw));
   end Native_Locale;

   --  A category's locale afresh, by the precedence files follows: the
   --  variable POSIX's order picks; for dates and numbers a portable LANG
   --  gives way to the desktop's configured formats; then the host's own.
   function Resolve (Category : Locale_Category) return String is
      Name    : constant String :=
        (case Category is
            when Message_Category => "LC_MESSAGES",
            when Time_Category    => "LC_TIME",
            when Number_Category  => "LC_NUMERIC");
      Decider : constant String := Hostkit.Desktop_Entries.Locale_Variable (Name);
      Value   : constant String := (if Decider = "" then "" else Variable_Locale (Decider));
   begin
      if Category = Message_Category then
         if Value /= "" then
            return Value;
         end if;
      else
         if Value /= "" and then not (Decider = "LANG" and then Is_Portable ("LANG")) then
            return Value;
         end if;
         declare
            Configured : constant String :=
              Hostkit.Host.Configured_Format_Locale
                ((if Category = Time_Category then Hostkit.Host.Time_Formats else Hostkit.Host.Number_Formats),
                 Hostkit.Environment.Value ("HOME", Default => ""));
         begin
            if Configured /= "" then
               return Normalize_Locale (Configured);
            elsif Value /= "" then
               return Value;
            end if;
         end;
      end if;
      declare
         Native : constant String := Native_Locale;
      begin
         return (if Native = "" then "en" else Native);
      end;
   end Resolve;

   function Remembered (Category : Locale_Category) return String is
   begin
      if not Memos (Category).Valid then
         Memos (Category) := (Valid => True, Value => To_Unbounded_String (Resolve (Category)));
      end if;
      return To_String (Memos (Category).Value);
   end Remembered;

   function System_Locale return String is (Remembered (Message_Category));
   function System_Time_Locale return String is (Remembered (Time_Category));
   function System_Number_Locale return String is (Remembered (Number_Category));

   procedure Reread_Locale_Environment is
   begin
      Memos := [others => (Valid => False, Value => Null_Unbounded_String)];
   end Reread_Locale_Environment;

   function Layout_Is_Right_To_Left return Boolean is (I18N.Locales.Is_Right_To_Left (System_Locale));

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
      Directory : constant String := Share_Root & "/i18n";
   begin
      --  A data folder not found is left to i18n's own search.
      if Ada.Directories.Exists (Directory) then
         I18N.Data_Store.Configure_Data_Dir (Directory);
      end if;
   end Locate_Locale_Data;

   procedure Load_Locale (Locale : String) is
      Path : constant String := Share_Root & "/locales/archive-" & Locale & ".catalog";
   begin
      if not Available or else (for some Item of Loaded_Locales => To_String (Item) = Locale) then
         return;
      end if;

      if Ada.Directories.Exists (Path) then
         declare
            Shard : Messages.Runtime.Load_Result;
         begin
            --  Not Load: a strict load that fails leaves the whole runtime
            --  invalid. A shard that does not load (malformed, or repeating a
            --  key) is skipped, and its texts fall back to the language's.
            Messages.Runtime.Load_File (Runtime, Path, Shard);
         end;
      end if;
      --  humanize's phrases in this locale's language too; a failed load
      --  leaves humanize its default wording for the language.
      if Humanize_Loaded then
         declare
            Phrases : Messages.Runtime.Load_Result;
         begin
            Humanize.Catalogs.Load_Phrases (Runtime, Phrases, Locale);
         end;
      end if;

      Loaded_Locales.Append (To_Unbounded_String (Locale));
      --  The new catalog may answer what an earlier render fell back on.
      Text_Cache.Clear;

      --  Then its parent, one subtag less (sr-Latn-RS, sr-Latn, sr).
      for Index in reverse Locale'Range loop
         if Locale (Index) = '-' then
            Load_Locale (Locale (Locale'First .. Index - 1));
            exit;
         end if;
      end loop;
   end Load_Locale;

   procedure Ensure_Initialized is
   begin
      if not Initialized then
         Initialized := True;
         Messages.Runtime.Initialize (Runtime, Share_Root & "/archive.catalog");
         Available := Messages.Runtime.Is_Valid (Runtime);
         if Available then
            declare
               Result : Messages.Runtime.Load_Result;
            begin
               --  humanize's own messages, beside archive's in one runtime;
               --  each locale's phrases are added as it is first used.
               Humanize.Catalogs.Load_Defaults (Runtime, Result, Locale => "en");
               Humanize_Loaded := Result.Status = Messages.Runtime.Loaded;
            end;
         end if;
      end if;
   end Ensure_Initialized;

   --  Ready to render in Locale (normalized): the catalogs loaded.
   procedure Prepare (Locale : String) is
   begin
      Ensure_Initialized;
      Load_Locale (Locale);
   end Prepare;

   function Render
     (Key    : String;
      Locale : String;
      Args   : Messages.Arguments.Arguments)
      return String
   is
      Result : constant Messages.Result.Render_Result :=
        Messages.Runtime.Render (Item => Runtime, Locale => Locale, Key => Key, Arguments => Args);
   begin
      return (if Result.Status = Messages.Result.Success then Messages.Result.Output_Text (Result.Text) else Key);
   end Render;

   --  Locale's text for Key: the regional message, else its language's, else
   --  the default's, else Key. Which catalog holds the key decides, never what
   --  the text says: a regional value equal to the English one still wins.
   function Regional_Text
     (Key    : String;
      Locale : String;
      Args   : Messages.Arguments.Arguments)
      return String
   is
      Rendered : constant String := Render (Key, Locale, Args);
      Dash     : constant Natural := Ada.Strings.Fixed.Index (Locale, "-");
   begin
      if Dash = 0 then
         return Rendered;
      end if;
      declare
         Language : constant String := Lower (Locale (Locale'First .. Dash - 1));
         Found    : constant Messages.Runtime.Resolve_Result := Messages.Runtime.Resolve (Runtime, Locale, Key);
         Resolver : constant String := Lower (Messages.Runtime.Resolved_Locale (Found));
      begin
         --  A catalog more specific than the language's holds the key.
         if Found.Status = Messages.Runtime.Found
           and then Resolver'Length > Language'Length
           and then Resolver (Resolver'First .. Resolver'First + Language'Length) = Language & '-'
         then
            return Rendered;
         end if;
         declare
            Language_Rendered : constant String := Render (Key, Language, Args);
         begin
            return (if Language_Rendered = Key then Rendered else Language_Rendered);
         end;
      end;
   end Regional_Text;

   function Text (Key : String; Locale : String := "") return String is
      Locale_Tag : constant String := Effective (Locale);
      --  A locale is a short identifier, never a NUL.
      Cache_Key  : constant String := Locale_Tag & ASCII.NUL & Key;
      Found      : constant Text_Maps.Cursor := Text_Cache.Find (Cache_Key);
      No_Args    : Messages.Arguments.Arguments;
   begin
      if Text_Maps.Has_Element (Found) then
         return Text_Maps.Element (Found);
      end if;
      Prepare (Locale_Tag);
      declare
         Rendered : constant String := (if Available then Regional_Text (Key, Locale_Tag, No_Args) else Key);
      begin
         if Natural (Text_Cache.Length) >= Max_Cached_Texts then
            Text_Cache.Clear;
         end if;
         Text_Cache.Include (Cache_Key, Rendered);
         return Rendered;
      end;
   end Text;

   function Text
     (Key       : String;
      Arguments : Argument_List;
      Locale    : String := "")
      return String
   is
      Locale_Tag : constant String := Effective (Locale);
      Args       : Messages.Arguments.Arguments;
   begin
      Prepare (Locale_Tag);
      if not Available then
         return Key;
      end if;
      for Item of Arguments loop
         Messages.Arguments.Set (Args, To_String (Item.Name), To_String (Item.Value));
      end loop;
      return Regional_Text (Key, Locale_Tag, Args);
   end Text;

   function Text
     (Key    : String;
      Name   : String;
      Value  : String;
      Locale : String := "")
      return String is
     (Text (Key, Argument_List'[1 => (To_Unbounded_String (Name), To_Unbounded_String (Value))], Locale));

   function Label_Value
     (Label  : String;
      Value  : String;
      Locale : String := "")
      return String is
     (Text
        ("format.label_value",
         Argument_List'
           [(To_Unbounded_String ("label"), To_Unbounded_String (Label)),
            (To_Unbounded_String ("value"), To_Unbounded_String (Value))],
         Locale));

   function Humanize_Context (Locale : String := "") return Humanize.Contexts.Context is
      Locale_Tag : constant String := Effective (Locale);
   begin
      Prepare (Locale_Tag);
      return Humanize.Contexts.Create (Runtime'Access, Locale_Tag);
   end Humanize_Context;

   function Humanize_Available return Boolean is
   begin
      Ensure_Initialized;
      return Humanize_Loaded;
   end Humanize_Available;

end Archive.Localization;
