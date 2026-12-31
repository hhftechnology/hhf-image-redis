package main
import(
 "fmt"
 "io"
 "net"
 "os"
 "os/exec"
 "strconv"
 "strings"
 "syscall"
)
const config="/run/redis/redis.conf"
const server="/usr/local/bin/redis-server"
const cli="/usr/local/bin/redis-cli"
const template="/redis/etc/redis.conf"
func fatal(s string){fmt.Fprintln(os.Stderr,s);os.Exit(1)}
func password()string {
 raw,path:=os.Getenv("REDIS_PASSWORD"),os.Getenv("REDIS_PASSWORD_FILE")
 if raw!=""&&path!="" {fatal("configure only one Redis password source")}
 if path!="" {f,e:=os.Open(path);if e!=nil{fatal("cannot read password file")}; b,e:=io.ReadAll(io.LimitReader(f,4098));c:=f.Close();if e!=nil||c!=nil{fatal("cannot read password file")};raw=strings.TrimSuffix(string(b),"\n")}
 if len(raw)<8||len(raw)>4096 {fatal("Redis password must contain 8–4096 printable bytes")}
 for _,c:=range []byte(raw){if c<32||c>126{fatal("Redis password contains unsupported control or non-ASCII bytes")}}
 return raw
}
func host(s string)bool {
 if net.ParseIP(s)!=nil{return true}
 if len(s)==0||len(s)>253{return false}
 for _,label:=range strings.Split(s,"."){if label==""||len(label)>63||label[0]=='-'||label[len(label)-1]=='-'{return false};for _,c:=range label{if !(c>='a'&&c<='z'||c>='A'&&c<='Z'||c>='0'&&c<='9'||c=='-'){return false}}}
 return true
}
func port()string {s:=os.Getenv("REDIS_PORT");n,e:=strconv.Atoi(s);if e!=nil||n<1||n>65535||strconv.Itoa(n)!=s{fatal("invalid Redis port")};return s}
func quote(s string)string {return "\""+strings.ReplaceAll(strings.ReplaceAll(s,"\\","\\\\"),"\"","\\\"")+"\""}
func run(path string,args []string,env []string){if e:=syscall.Exec(path,append([]string{path},args...),env);e!=nil{fatal("could not execute Redis component")}}
func authEnv(p string)[]string{
 env:=make([]string,0)
 for _,s:=range os.Environ(){if !strings.HasPrefix(s,"REDISCLI_AUTH=")&&!strings.HasPrefix(s,"REDIS_PASSWORD=")&&!strings.HasPrefix(s,"REDIS_PASSWORD_FILE="){env=append(env,s)}}
 return append(env,"REDISCLI_AUTH="+p)
}
func start(mode string,args []string){
 p:=password(); bind:=os.Getenv("REDIS_IP");if net.ParseIP(bind)==nil{fatal("invalid Redis bind IP")}
 data:="include "+template+"\nprotected-mode yes\nbind "+bind+"\nport "+port()+"\nrequirepass "+quote(p)+"\nmasterauth "+quote(p)+"\ndir /redis/var\npidfile /run/redis/redis.pid\ndaemonize no\n"
 switch mode{
 case "--server":if len(args)!=0{fatal("server takes no arguments")}
 case "--replica":if len(args)!=1||!host(args[0]){fatal("replica requires valid upstream hostname")};data+="replicaof "+args[0]+" 6379\n"
 case "--in-memory":if len(args)!=0{fatal("memory mode takes no arguments")}; data+="save \"\"\nappendonly no\nshutdown-on-sigterm nosave\nshutdown-on-sigint nosave\n"
 default:fatal("unsupported mode")
 }
 if e:=os.MkdirAll("/run/redis",0700);e!=nil{fatal("cannot prepare Redis run directory")}
 f,e:=os.OpenFile(config,os.O_WRONLY|os.O_CREATE|os.O_TRUNC|syscall.O_NOFOLLOW,0600);if e!=nil{fatal("cannot write Redis runtime configuration")}
 _,e=f.WriteString(data);c:=f.Close();if e!=nil||c!=nil{fatal("cannot write Redis runtime configuration")}
 env:=make([]string,0)
 for _,s:=range os.Environ(){if !strings.HasPrefix(s,"REDIS_PASSWORD=")&&!strings.HasPrefix(s,"REDIS_PASSWORD_FILE="){env=append(env,s)}}
 run(server,[]string{config},env)
}
func copyEtc(){
 b,e:=os.ReadFile(template);if e!=nil{fatal("cannot read default config")}
 f,e:=os.OpenFile("/pvc/etc/redis.conf",os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW,0600)
 if os.IsExist(e){return};if e!=nil{fatal("cannot initialize PVC config")}
 _,e=f.Write(b);c:=f.Close();if e!=nil||c!=nil{fatal("cannot initialize PVC config")}
}
func main(){
 mode:="--server";args:=[]string{}
 if len(os.Args)>1{mode=os.Args[1];args=os.Args[2:]}
 switch mode{
 case "--server","--replica","--in-memory":start(mode,args)
 case "--health":if len(args)!=0{fatal("health takes no arguments")}; c:=exec.Command(cli,"-e","--raw","-h","127.0.0.1","-p",port(),"PING");c.Env=authEnv(password());b,e:=c.Output();if e!=nil||strings.TrimSpace(string(b))!="PONG"{fatal("Redis health failed")}
 case "--cmd":h:=os.Getenv("REDIS_HOST");if h==""{h="127.0.0.1"};if !host(h)||len(args)==0{fatal("invalid Redis command")};run(cli,append([]string{"-e","--raw","-h",h,"-p",port()},args...),authEnv(password()))
 case "--pvc-copy-etc":if len(args)!=0{fatal("PVC mode takes no arguments")};copyEtc()
 default:fatal("unknown Redis mode")
 }
}
