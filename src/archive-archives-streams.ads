with Archive.Archives.Errors;
with Zlib;

package Archive.Archives.Streams is
   Default_Chunk_Size : constant Positive := 32_768;

   --  No default for Length: with one the type would be definite, and GNAT
   --  sizes a definite result for the largest Length there could be -- a
   --  2 GiB secondary-stack block for every call, never touched but counted
   --  against any memory ceiling. Without it each result is the size it is.
   type Buffered_Source (Length : Natural) is record
      Status : Archive.Archives.Errors.Error_Code := Archive.Archives.Errors.Ok;
      Bytes  : Zlib.Byte_Array (1 .. Length);
   end record;

   function Read_Bounded
     (Path       : String;
      Max_Bytes  : Positive;
      Chunk_Size : Positive := Default_Chunk_Size)
      return Buffered_Source;

   function Read_Prefix
     (Path      : String;
      Max_Bytes : Positive)
      return Buffered_Source;
end Archive.Archives.Streams;
