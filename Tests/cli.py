import sys, pathlib, subprocess, tempfile, json, os
cli = pathlib.Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as d:
    home = pathlib.Path(d)
    a,b = home/'录制', home/'回放'
    for root,course in ((a,'微积分'),(b,'计算机组成')):
        root.mkdir()
        for ext in ('讲义.txt','笔记.md'):
            (root/f'{course}-{ext}').write_text(f'内容{ext}')
    p = subprocess.Popen([cli,'record',a,'课程=微积分'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    assert '开始录制' in p.stderr.readline()
    (a/'微积分').mkdir()
    for ext in ('讲义.txt','笔记.md'):
        (a/f'微积分-{ext}').rename(a/'微积分'/ext)
    data,err = p.communicate('\n',timeout=10)
    assert p.returncode==0,err
    assert '微积分' not in data and d not in data and len(json.loads(data)['steps'])==3
    script = home/'workflow.json'
    script.write_text(data)
    cmd = [cli,script,b,'课程=计算机组成']
    subprocess.run([cli,'Examples/course.json',b,'课程=计算机组成'],check=True)
    subprocess.run(cmd,check=True)
    assert not (b/'计算机组成').exists()
    subprocess.run(cmd+['--apply'],check=True)
    assert subprocess.run(cmd+['--apply'],capture_output=True).returncode!=0
    for ext in ('讲义.txt','笔记.md'):
        assert (b/'计算机组成'/ext).read_text()==f'内容{ext}'
    print("PASS CLI 录制、参数化、替换参数、预览、执行、重复执行防覆盖")
    hidden = home/'hidden'
    hidden.mkdir()
    subprocess.run(['chflags','hidden',hidden],check=True)
    script.write_text(json.dumps(dict(version=1,steps=[dict(action='mkdir',to='new'),dict(action='mkdir',to='hidden')])))
    for flags in ([],['--apply']):
        result=subprocess.run([cli,script,home,*flags],capture_output=True,text=True)
        assert result.returncode==1 and not (home/'new').exists() and hidden.exists() and '隐藏' in result.stderr
    print('PASS 预览和执行均提前识别隐藏目标')
    frozen=home/'frozen'
    frozen.write_text('原文')
    script.write_text(json.dumps(dict(version=1,steps=[dict(action='mkdir',to='new'),{'action':'move','from':'frozen','to':'new/file'}])))
    subprocess.run(['chflags','uchg',frozen],check=True)
    try:
        for flags in ([],['--apply']):
            result=subprocess.run([cli,script,home,*flags],capture_output=True,text=True)
            assert result.returncode==1 and '已锁定' in result.stderr and not (home/'new').exists() and frozen.read_text()=='原文'
    finally:
        subprocess.run(['chflags','nouchg',frozen],check=True)
    print('PASS 预览与执行均在第一步之前拦截锁定文件')
    # A per-file ACL can still reject a move after the parent check succeeds.
    subprocess.run(['chmod','+a','everyone deny delete',frozen],check=True)
    try:
        result=subprocess.run([cli,script,home,'--apply'],capture_output=True,text=True)
        assert result.returncode==1 and '已回退' in result.stderr and not (home/'new').exists() and frozen.read_text()=='原文'
    finally:
        subprocess.run(['chmod','-N',frozen],check=True)
    print('PASS 文件权限导致移动失败时完整回退')
    locked = home/'只读'
    locked.mkdir()
    sample = locked/'原件'
    sample.write_text('原文')
    locked.chmod(0o555)
    try:
        for src,dst in [('只读/原件','新位置'), ('只读测试','只读/目标')]:
            (home/'只读测试').write_text('待归档')
            steps=[dict(action='mkdir',to='预备'),dict(action='move', **{'from':src,'to':dst})]
            script.write_text(json.dumps(dict(version=1,steps=steps)))
            for flags in ([],['--apply']):
                r = subprocess.run([cli,script,home,*flags],capture_output=True,text=True)
                assert r.returncode == 1 and '只读' in r.stderr and '不可写' in r.stderr
                assert not (home/'预备').exists() and (home/src).exists() and not (home/dst).exists()
    finally:
        locked.chmod(0o755)
    print('PASS 预览与执行均提前阻止源目录或目标目录不可写的流程')
