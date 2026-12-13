with Guikit.Palette;

--  Case folding for matching what a person types against names: full Unicode
--  (Guikit.Unicode_Folding) over the i18n crate's NFC, so a query in any
--  script matches and a name stored decomposed matches the composed letters
--  typed. The same folding files filters and searches with.
package Archive.Folding is

   --  Text folded for a case-insensitive match (for comparing only).
   --
   --  @param Text UTF-8 text.
   --  @return The folded text.
   function Fold_Case (Text : String) return String;

   --  Whether Haystack, folded, contains Folded_Needle.
   --
   --  @param Haystack UTF-8 text, as stored.
   --  @param Folded_Needle A query already folded with Fold_Case.
   --  @return True when it occurs (always for an empty needle).
   function Contains_Folded (Haystack : String; Folded_Needle : String) return Boolean;

   --  Fold_Case, as the command palette takes it (Guikit.Command_Palette.Set_Folding).
   Fold : constant Guikit.Palette.Fold_Function;

private

   Fold : constant Guikit.Palette.Fold_Function := Fold_Case'Access;

end Archive.Folding;
