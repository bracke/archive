with AUnit.Test_Suites;

--  archive's user-visible text handled as files handles it: catalogs and
--  their locale fallback, messages with arguments, sizes and times in the
--  locale's own words and digits, folding for the filter, and the editing
--  of a text field.
package Archive_Suite.Text is

   --  @return The suite of text tests.
   function Suite return AUnit.Test_Suites.Access_Test_Suite;

end Archive_Suite.Text;
