# extract_cp4a.py TOOLDIR ARGS...: Omamobile's extract-camera-data for the CP4A camera HAL
# (liblyric_hwl.so sha256 8b62c456...). Three things differ from the builds it knows:
#  - the register-access object has one more virtual function (write 0x68, masked write 0x78);
#  - mode records are 1432 bytes, not 1424; the pixel rate is still at 0x150;
#  - a field of some records is never set, and what the emulator's heap held there before looks
#    like a mode list of another sensor. Real lists are one record apart.
import sys; sys.path.insert(0,sys.argv.pop(1)); import extract_camera_data as x
x.PHY_SLOT_WRITE,x.PHY_SLOT_UPDATE=0x68,0x78
x.SAMSUNG_REC_SIZE=1432
found=x.samsung_mode_vector
def records(emu,begin):
    r=found(emu,begin)
    return r and [(o,l) for o,l in r if (o-r[0][0])%1432==0]
x.samsung_mode_vector=records
x.main()
