with Ada.Directories;
with Archive.Archives.Errors;
with Zlib;

--  The bytes of an archive, read at offsets: a file the caller already holds
--  open, or the file at a path. A reader given a source reads only through
--  it, so a caller holding a handle never has the archive reopened by name,
--  which needs no host feature beyond seeking and reading that handle.
package Archive.Archives.Byte_Sources is
   type Byte_Source is limited interface;

   --  The source's length in bytes. Raises an exception when unknown; the
   --  readers report that as Read_Failed.
   function Size (Input : in out Byte_Source) return Ada.Directories.File_Size is abstract;

   --  Fill all of Bytes from Offset on. Status is Ok only when every byte was
   --  read; a source past its end or failing to read gives Read_Failed.
   procedure Read
     (Input  : in out Byte_Source;
      Offset : Natural;
      Bytes  : out Zlib.Byte_Array;
      Status : out Archive.Archives.Errors.Error_Code) is abstract;

   --  The file at Path, opened anew for each request, as the path-taking
   --  readers have always read it.
   type Path_Source (Length : Natural) is limited new Byte_Source with record
      Path : String (1 .. Length);
   end record;

   overriding function Size (Input : in out Path_Source) return Ada.Directories.File_Size;
   overriding procedure Read
     (Input  : in out Path_Source;
      Offset : Natural;
      Bytes  : out Zlib.Byte_Array;
      Status : out Archive.Archives.Errors.Error_Code);

   function From_Path (Path : String) return Path_Source is
     (Length => Path'Length, Path => Path);
end Archive.Archives.Byte_Sources;
