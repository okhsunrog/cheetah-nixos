package dev.cheetah.dqetest;
import android.app.Activity;
import android.view.*;
import android.graphics.*;
public class Probe extends Activity {
 public void onCreate(android.os.Bundle state){
  super.onCreate(state);
  int mode=getIntent().getIntExtra("mode",0);
  getWindow().setColorMode(mode);
  getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
  setContentView(new View(this){
   Paint p=new Paint();
   ColorSpace cs=ColorSpace.get(mode==1? ColorSpace.Named.DISPLAY_P3:ColorSpace.Named.SRGB);
   int pos;
   protected void onDraw(Canvas c){
    int w=getWidth(), h=getHeight();
    for(int i=0;i<3;i++){
     p.setColor(Color.pack(i==0?.5f:0f,i==1?.5f:0f,i==2?.5f:0f,1f,cs));
     c.drawRect(i*w/3,0,(i+1)*w/3,h/2,p);
    }
    for(int x=0;x<w;x++){
     float v=x/(w-1f);
     p.setColor(Color.pack(v,v,v,1f,cs));
     c.drawRect(x,h/2,x+1,h,p);
    }
    p.setColor(Color.GRAY);c.drawRect(pos++%w,h/2,pos%w+4,h/2+6,p);
    postInvalidateOnAnimation();
   }
  });
 }
}
