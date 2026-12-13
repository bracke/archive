with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Strings.UTF_Encoding.Wide_Wide_Strings;

with AUnit;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Guikit.Input;

with Archive.Application;
with Archive.Commands;
with Archive.Display_Text;
with Archive.Folding;
with Archive.GUI_Runtime;
with Archive.Localization;
with Archive.Model;
with Archive.UI;

package body Archive_Suite.Text is
   use Ada.Strings.Unbounded;
   use AUnit.Assertions;

   type Text_Test_Case is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Text_Test_Case) return AUnit.Message_String;
   overriding procedure Register_Tests (T : in out Text_Test_Case);

   procedure Test_Locale_Fallback (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Arguments (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Sizes (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Times (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Folding (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Field_Editing (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Help (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding function Name (T : Text_Test_Case) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("archive text, as files handles it");
   end Name;

   overriding procedure Register_Tests (T : in out Text_Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Locale_Fallback'Access, "catalog locale fallback");
      Register_Routine (T, Test_Arguments'Access, "messages with arguments");
      Register_Routine (T, Test_Sizes'Access, "sizes in the locale's words");
      Register_Routine (T, Test_Times'Access, "times in the locale's words");
      Register_Routine (T, Test_Folding'Access, "filter folding");
      Register_Routine (T, Test_Field_Editing'Access, "path field editing");
      Register_Routine (T, Test_Help'Access, "translated --help");
   end Register_Tests;

   --  Equal, or a failure saying what came instead.
   procedure Assert_Equal (Actual, Expected, Message : String) is
   begin
      Assert (Actual = Expected, Message & ": got """ & Actual & """, expected """ & Expected & """");
   end Assert_Equal;

   function Contains (Text, Part : String) return Boolean is (Ada.Strings.Fixed.Index (Text, Part) > 0);

   --  UTF-8 for text written in the source as characters.
   function U (Text : Wide_Wide_String) return String is
     (Ada.Strings.UTF_Encoding.Wide_Wide_Strings.Encode (Text));

   procedure Test_Locale_Fallback (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package L renames Archive.Localization;
      English : constant String := L.Text ("ui.status.ready", "en");
   begin
      Assert_Equal (L.Normalize_Locale ("de_AT.UTF-8"), "de-AT", "a POSIX name becomes a tag");
      Assert_Equal (L.Normalize_Locale ("sr_RS.UTF-8@latin"), "sr-Latn-RS", "a script modifier becomes a subtag");
      Assert_Equal (L.Normalize_Locale ("ca_ES@valencia"), "ca-ES-valencia", "@valencia is kept as a variant");
      Assert_Equal (L.Normalize_Locale ("POSIX"), "en", "the portable locale is English");
      Assert_Equal (L.Normalize_Locale ("../../etc"), "en", "a path is no locale");
      Assert_Equal (English, "Archive ready.", "the default catalog");
      --  de-AT has a catalog of its own (date names only): the language's
      --  messages answer for it.
      Assert (L.Text ("ui.status.ready", "de") /= English, "German is translated");
      Assert_Equal (L.Text ("ui.status.ready", "de-AT"), L.Text ("ui.status.ready", "de"), "de-AT falls back to de");
      Assert_Equal (L.Text ("ui.status.ready", "de_CH.UTF-8"), L.Text ("ui.status.ready", "de"), "de-CH too");
      --  A regional catalog's own value wins over its language's.
      Assert_Equal (L.Text ("time.weekday.monday", "de-AT"), "Montag", "a regional value");
      --  Untranslated: Japanese has date names only, an unknown language none.
      Assert_Equal (L.Text ("ui.status.ready", "ja"), English, "an untranslated message is English");
      Assert_Equal (L.Text ("ui.status.ready", "xx-YY"), English, "an unknown locale is English");
      Assert_Equal (L.Text ("time.weekday.monday", "ja"), U ("月曜日"), "Japanese date names come from CLDR");
      Assert_Equal (L.Text ("no.such.key", "de"), "no.such.key", "a missing key is the key");
      --  The app's name stays as it is.
      Assert_Equal (L.Text ("application.title", "de"), "Archive", "the name is not translated");
      Assert_Equal (L.Text ("application.title", "ar"), "Archive", "not in Arabic either");
      --  The system locale, from the environment.
      Ada.Environment_Variables.Set ("LC_ALL", "da_DK.UTF-8");
      L.Reread_Locale_Environment;
      Assert_Equal (L.System_Locale, "da-DK", "LC_ALL decides the message locale");
      Assert_Equal (L.System_Time_Locale, "da-DK", "and the date locale");
      Assert_Equal (L.Text ("ui.status.ready"), L.Text ("ui.status.ready", "da"), "Text speaks the system locale");
      Assert (not L.Layout_Is_Right_To_Left, "Danish reads left to right");
      Ada.Environment_Variables.Set ("LC_ALL", "ar_EG.UTF-8");
      L.Reread_Locale_Environment;
      Assert (L.Layout_Is_Right_To_Left, "Arabic reads right to left");
      Ada.Environment_Variables.Set ("LC_ALL", "C");
      L.Reread_Locale_Environment;
      Assert_Equal (L.System_Locale, "en", "C is English");
   end Test_Locale_Fallback;

   procedure Test_Arguments (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package L renames Archive.Localization;
      Row : constant L.Argument_List :=
        [(To_Unbounded_String ("name"), To_Unbounded_String ("notes.txt")),
         (To_Unbounded_String ("kind"), To_Unbounded_String ("K"))];
   begin
      Assert_Equal (L.Text ("ui.row.description", Row, "en"), "notes.txt, K", "English fills its placeholders");
      Assert_Equal
        (L.Text ("ui.row.description.selected", "description", "notes.txt", "en"), "notes.txt, selected",
         "one argument");
      declare
         German : constant String := L.Text ("ui.row.description.selected", "description", "notes.txt", "de");
         Arabic : constant String := L.Text ("ui.row.description.selected", "description", "notes.txt", "ar");
      begin
         Assert (Contains (German, "notes.txt") and then German /= "notes.txt, selected",
                 "German fills it in its own words: " & German);
         Assert (Contains (Arabic, "notes.txt") and then not Contains (Arabic, "selected"),
                 "Arabic fills it in its own words: " & Arabic);
         Assert_Equal (L.Text ("ui.row.description.selected", "description", "notes.txt", "de-AT"), German,
                       "a region takes its language's pattern");
      end;
      Assert_Equal (L.Label_Value ("Size", "4 B", "en"), "Size: 4 B", "a label and its value");
      Assert_Equal
        (L.Label_Value ("Taille", "4 o", "fr"), "Taille" & Character'Val (16#C2#) & Character'Val (16#A0#) & ": 4 o",
         "French puts a no-break space before the colon");
   end Test_Arguments;

   procedure Test_Sizes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package D renames Archive.Display_Text;
   begin
      Assert (Archive.Localization.Humanize_Available, "humanize's phrases load beside archive's catalog");
      Assert_Equal (D.Size_Text (1_500_000, "en"), "1.5 MB", "an English size");
      Assert_Equal (D.Size_Text (1_500_000, "de"), "1,5 MB", "a German size");
      Assert_Equal (D.Size_Text (1_500_000, "ar"), U ("١٫٥ م.ب"), "an Arabic size, in Arabic-Indic digits");
      Assert_Equal (D.Size_Text (512, "en"), "512 bytes", "bytes, in humanize's words");
      Assert_Equal (D.Grouped_Integer_Text (1_234_567, "en"), "1,234,567", "English grouping");
      Assert_Equal (D.Grouped_Integer_Text (1_234_567, "de"), "1.234.567", "German grouping");
      Assert_Equal (D.Grouped_Integer_Text (1_234_567, "ar"), U ("١٬٢٣٤٬٥٦٧"), "Arabic digits and grouping");
   end Test_Sizes;

   procedure Test_Times (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package D renames Archive.Display_Text;
      use type Ada.Calendar.Time;
      --  Local wall-clock times, as the display reads them back.
      Moment   : constant Ada.Calendar.Time := Ada.Calendar.Time_Of (2026, 3, 5, 14.0 * 3600.0 + 30.0 * 60.0);
      Same_Day : constant Ada.Calendar.Time := Ada.Calendar.Time_Of (2026, 3, 5, 18.0 * 3600.0);
      Later    : constant Ada.Calendar.Time := Ada.Calendar.Time_Of (2026, 3, 20, 12.0 * 3600.0);
      Parsed   : Ada.Calendar.Time;
      Rejected : array (1 .. 3) of Ada.Calendar.Time;
   begin
      Assert_Equal (D.Full_Time_Text (Moment, "en"), U ("Mar 5, 2026 2:30:00 PM"), "an English date and time");
      Assert_Equal (D.Full_Time_Text (Moment, "de"), "05.03.2026 14:30:00", "a German date and time");
      Assert_Equal
        (D.Full_Time_Text (Moment, "ar"), U ("٠٥‏/٠٣‏/٢٠٢٦ ٢:٣٠:٠٠ م"), "an Arabic date and time");
      Assert_Equal (D.Humanized_Time_Text (Moment, Later, "en"), U ("Mar 5, 2026 2:30 PM"), "an older English time");
      Assert_Equal (D.Humanized_Time_Text (Moment, Later, "de"), "05.03.2026 14:30", "an older German time");
      Assert_Equal (D.Humanized_Time_Text (Moment, Same_Day, "en"), U ("today 2:30 PM"), "today, in English");
      Assert_Equal (D.Humanized_Time_Text (Moment, Same_Day, "de"), "heute 14:30", "today, in German");
      Assert_Equal (D.Humanized_Time_Text (Moment, Moment + 10.0, "de"), "Jetzt", "within a minute, in German");
      --  2026-03-05 14:30 UTC, as tar, cpio and ar store it.
      Assert (D.Epoch_Time ("1772721000", Parsed)
              and then Parsed = Ada.Calendar.Formatting.Time_Of (2026, 3, 5, 14, 30, 0, Time_Zone => 0),
              "a stored modification time is read");
      Assert (not D.Epoch_Time ("", Rejected (1)), "no stored time");
      Assert (not D.Epoch_Time ("12x", Rejected (2)), "not a number");
      Assert (not D.Epoch_Time ("99999999999999999", Rejected (3)), "out of the calendar's range");
   end Test_Times;

   procedure Test_Folding (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package F renames Archive.Folding;
      --  "ä" composed (U+00E4) and decomposed (a, U+0308).
      Composed   : constant String := Character'Val (16#C3#) & Character'Val (16#A4#);
      Decomposed : constant String := "a" & Character'Val (16#CC#) & Character'Val (16#88#);
      Upper      : constant String := Character'Val (16#C3#) & Character'Val (16#84#);
   begin
      Assert (F.Contains_Folded ("Bericht-" & Upper & "nderung.txt", F.Fold_Case (Composed)),
              "an upper-case umlaut matches a lower-case query");
      Assert (F.Contains_Folded ("b" & Decomposed & "r.txt", F.Fold_Case ("B" & Composed & "R")),
              "a decomposed name matches the composed letters typed");
      Assert (F.Contains_Folded (U ("АРХИВ.zip"), F.Fold_Case (U ("архив"))), "Cyrillic folds too");
      Assert (not F.Contains_Folded ("readme.md", F.Fold_Case ("zip")), "no false match");
   end Test_Folding;

   procedure Test_Field_Editing (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Runtime : Archive.GUI_Runtime.Runtime_State;
      None    : constant Guikit.Input.Modifier_Set := Guikit.Input.No_Modifiers;
      Ctrl    : constant Guikit.Input.Modifier_Set := [Guikit.Input.Control_Key => True, others => False];

      function Typed return String is (Archive.Model.Dialog_Text (Archive.GUI_Runtime.Model (Runtime)));
      function Caret return Natural is (Archive.Model.Dialog_Cursor (Archive.GUI_Runtime.Model (Runtime)));
   begin
      Archive.GUI_Runtime.Initialize (Runtime, Locale => "en");
      declare
         Ignored : constant Archive.UI.Dispatch_Result :=
           Archive.GUI_Runtime.Dispatch_Command
             (Runtime, Archive.Commands.Open_Archive_Command, Archive.UI.Toolbar_Source);
      begin
         Assert (Archive.UI.Dialog_Takes_Path (Archive.Model.Active_Dialog (Archive.GUI_Runtime.Model (Runtime))),
                 "Open Archive asks for a path");
      end;
      Archive.GUI_Runtime.Text_Typed (Runtime, "/tmp/b" & Character'Val (16#C3#) & Character'Val (16#A4#) & "r.zip");
      Assert_Equal (Typed, U ("/tmp/bär.zip"), "typed text is inserted");
      Assert (Caret = Typed'Length, "the caret follows the typing");
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Home, None);
      Assert (Caret = 0, "Home goes to the start");
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Right, Ctrl);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Right, Ctrl);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_End, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Left, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Left, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Left, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Left, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Left, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Backspace, None);
      Assert_Equal (Typed, "/tmp/br.zip", "Backspace deletes the whole character before the caret");
      Archive.GUI_Runtime.Text_Typed (Runtime, "o");
      Assert_Equal (Typed, "/tmp/bor.zip", "typing inserts at the caret");
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Delete, None);
      Assert_Equal (Typed, "/tmp/bo.zip", "Delete removes the character after it");
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_End, None);
      Archive.GUI_Runtime.Key_Pressed (Runtime, Guikit.Input.Key_Backspace, Ctrl);
      Assert (Typed'Length < String'("/tmp/bo.zip")'Length - 1, "Ctrl+Backspace deletes a word: " & Typed);
   end Test_Field_Editing;

   procedure Test_Help (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      English : constant String := Archive.Application.Help_Text ("en");
      German  : constant String := Archive.Application.Help_Text ("de");
      Arabic  : constant String := Archive.Application.Help_Text ("ar");

      procedure Check_Translated (Help : String) is
      begin
         Assert (not Contains (Help, "Usage:"), "translated: " & Help);
         Assert (Contains (Help, "--headless-smoke") and then Contains (Help, "--headless-gui")
                 and then Contains (Help, "--live-smoke") and then Contains (Help, "--version")
                 and then Contains (Help, "--help"),
                 "every option name survives translation: " & Help);
         Assert (Contains (Help, "Archive"), "the app's name survives translation");
      end Check_Translated;
   begin
      Assert (Contains (English, "Usage: archive"), "the English usage line");
      Assert (Contains (English, "  --headless-gui"), "options are listed, indented");
      Check_Translated (German);
      Check_Translated (Arabic);
   end Test_Help;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := AUnit.Test_Suites.New_Suite;
   begin
      --  Numbers, dates and NFC from archive's own share/i18n.
      Archive.Localization.Locate_Locale_Data;
      Result.Add_Test (new Text_Test_Case);
      return Result;
   end Suite;

end Archive_Suite.Text;
